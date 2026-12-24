use std::ffi::{c_char, c_void, CStr};
use std::path::{Path, PathBuf};

#[cfg(feature = "passthru-output-spike")]
use std::sync::atomic::{AtomicBool, Ordering};
#[cfg(feature = "passthru-output-spike")]
use std::sync::mpsc::SyncSender;
#[cfg(feature = "passthru-output-spike")]
use std::sync::mpsc::{self, Receiver};
#[cfg(feature = "passthru-output-spike")]
use std::sync::Arc;

const BRIDGE_VERSION: &[u8] = concat!(env!("CARGO_PKG_VERSION"), "\0").as_bytes();

#[cfg(target_os = "macos")]
mod session_config;

#[cfg(target_os = "macos")]
mod peer_signature;

/// Whether the driverless session can emit the Kanata key `key_name` as an
/// output: 1 yes, 0 no, -1 unknown key name or bad arguments. Uses exactly the
/// rule session validation applies, so Swift never keeps its own copy of it.
#[cfg(target_os = "macos")]
#[unsafe(no_mangle)]
pub extern "C" fn keypath_kanata_bridge_session_output_key_supported(
    key_name: *const c_char,
    supported_usages: *const u32,
    supported_count: usize,
) -> i32 {
    if key_name.is_null()
        || supported_usages.is_null()
        || supported_count == 0
        || supported_count > 512
    {
        return -1;
    }
    let Ok(name) = unsafe { CStr::from_ptr(key_name) }.to_str() else {
        return -1;
    };
    let usages = unsafe { std::slice::from_raw_parts(supported_usages, supported_count) };
    match session_config::output_key_name_supported(name, usages) {
        Some(true) => 1,
        Some(false) => 0,
        None => -1,
    }
}

/// Validate the supported session profile using Kanata's actual parsed action
/// tree. The host supplies its key map, so this cannot drift from CG translation.
#[cfg(target_os = "macos")]
#[unsafe(no_mangle)]
pub extern "C" fn keypath_kanata_bridge_validate_session_config(
    config_path: *const c_char,
    supported_usages: *const u32,
    supported_count: usize,
    error_buffer: *mut c_char,
    error_buffer_len: usize,
) -> bool {
    let Some(path) = parse_config_path(config_path, error_buffer, error_buffer_len) else {
        return false;
    };
    if supported_usages.is_null() || supported_count == 0 || supported_count > 512 {
        write_error(error_buffer, error_buffer_len, "invalid session key map");
        return false;
    }
    let usages = unsafe { std::slice::from_raw_parts(supported_usages, supported_count) };
    match kanata_parser::cfg::new_from_file(Path::new(&path)) {
        Ok(cfg) if session_config::supported(&cfg, usages) => {
            write_error(error_buffer, error_buffer_len, "");
            true
        }
        Ok(_) => {
            write_error(error_buffer, error_buffer_len, "configuration uses something the session engine does not support (device filters, Caps Lock remapping, unsupported keys or actions)");
            false
        }
        Err(_) => {
            write_error(
                error_buffer,
                error_buffer_len,
                "configuration could not be parsed by Kanata",
            );
            false
        }
    }
}

/// Additive admission API. supported_usages is the OUTPUT key map; managed Caps
/// supplies logical HID 57 input without authorizing Caps Lock or F18 output.
/// F18 is the intermediate; see the `_reserving` variant for a chosen one.
#[cfg(target_os = "macos")]
#[unsafe(no_mangle)]
pub extern "C" fn keypath_kanata_bridge_validate_session_config_with_managed_caps(
    config_path: *const c_char,
    supported_usages: *const u32,
    supported_count: usize,
    managed_caps: bool,
    error_buffer: *mut c_char,
    error_buffer_len: usize,
) -> bool {
    keypath_kanata_bridge_validate_session_config_with_managed_caps_reserving(
        config_path,
        supported_usages,
        supported_count,
        managed_caps,
        109,
        error_buffer,
        error_buffer_len,
    )
}

/// Managed-Caps admission with an explicit intermediate: `reserved_usage` is
/// the keyboard-page usage (F13-F20) Caps travels as, which the profile may
/// neither read nor emit. Ignored when `managed_caps` is false.
#[cfg(target_os = "macos")]
#[unsafe(no_mangle)]
pub extern "C" fn keypath_kanata_bridge_validate_session_config_with_managed_caps_reserving(
    config_path: *const c_char,
    supported_usages: *const u32,
    supported_count: usize,
    managed_caps: bool,
    reserved_usage: u32,
    error_buffer: *mut c_char,
    error_buffer_len: usize,
) -> bool {
    let Some(path) = parse_config_path(config_path, error_buffer, error_buffer_len) else {
        return false;
    };
    if supported_usages.is_null() || supported_count == 0 || supported_count > 512 {
        write_error(error_buffer, error_buffer_len, "invalid session key map");
        return false;
    }
    if managed_caps && session_config::intermediate_key(reserved_usage).is_none() {
        write_error(
            error_buffer,
            error_buffer_len,
            "invalid managed Caps intermediate key",
        );
        return false;
    }
    let usages = unsafe { std::slice::from_raw_parts(supported_usages, supported_count) };
    match kanata_parser::cfg::new_from_file(Path::new(&path)) {
        Ok(cfg)
            if if managed_caps {
                session_config::supported_with_managed_caps_reserving(&cfg, usages, reserved_usage)
            } else {
                session_config::supported(&cfg, usages)
            } =>
        {
            write_error(error_buffer, error_buffer_len, "");
            true
        }
        Ok(_) => {
            write_error(
                error_buffer,
                error_buffer_len,
                if managed_caps {
                    "configuration is unsafe for managed Caps Lock (Caps/reserved-key output, reserved input, unresolved source/repeat, overrides/chords, or unsupported keys/actions)"
                } else {
                    "configuration uses something the session engine does not support (device filters, Caps Lock remapping, unsupported keys or actions)"
                },
            );
            false
        }
        Err(_) => {
            write_error(
                error_buffer,
                error_buffer_len,
                "configuration could not be parsed by Kanata",
            );
            false
        }
    }
}

#[cfg(feature = "passthru-output-spike")]
struct PassthruRuntime {
    runtime: Arc<parking_lot::Mutex<kanata_state_machine::Kanata>>,
    output_rx: Receiver<kanata_state_machine::oskbd::InputEvent>,
    processing_tx: parking_lot::Mutex<Option<SyncSender<kanata_state_machine::oskbd::KeyEvent>>>,
    /// A bound, listening Unix-domain socket for engine control, owned here
    /// until start() hands it to the server.
    control_listener: parking_lot::Mutex<Option<std::os::fd::OwnedFd>>,
    /// The one process allowed on the control socket: PID and PID version.
    control_owner: (i32, u32),
    /// The code requirement every control peer must satisfy: this process's
    /// own designated requirement (ADR-046 phase 4).
    control_requirement: Option<String>,
    control_handle: parking_lot::Mutex<Option<kanata_state_machine::tcp_server::ControlHandle>>,
    started: AtomicBool,
}

#[cfg(feature = "passthru-output-spike")]
fn session_input_policy(cfg: &mut kanata_parser::cfg::Cfg) {
    session_config::preserve_native_modifiers(cfg);
}

/// Whether the engine has nothing in flight: no undecided key, queued input
/// or timed state. Never blocks the event tap: a held lock reads as busy.
#[cfg(feature = "passthru-output-spike")]
#[unsafe(no_mangle)]
pub extern "C" fn keypath_kanata_bridge_passthru_engine_is_idle(runtime: *mut c_void) -> bool {
    if runtime.is_null() {
        return false;
    }
    let runtime = unsafe { &*(runtime.cast::<PassthruRuntime>()) };
    runtime.runtime.try_lock().is_some_and(|k| k.is_idle())
}

/// Modifier ordering may ignore the Caps Word timer, but never pending layout
/// work. Keep the full idle query above for loop/replay semantics.
#[cfg(feature = "passthru-output-spike")]
#[unsafe(no_mangle)]
pub extern "C" fn keypath_kanata_bridge_passthru_modifier_sequence_is_idle(
    runtime: *mut c_void,
) -> bool {
    if runtime.is_null() {
        return false;
    }
    let runtime = unsafe { &*(runtime.cast::<PassthruRuntime>()) };
    runtime
        .runtime
        .try_lock()
        .is_some_and(|k| k.is_modifier_sequencing_idle())
}

/// Enqueue the trigger in the SAME FIFO as hardware input. No engine lock,
/// socket or parsing on the event tap. Refusal drops only this optional request;
/// hardware input retains its existing failure policy.
#[cfg(feature = "passthru-output-spike")]
#[unsafe(no_mangle)]
pub extern "C" fn keypath_kanata_bridge_passthru_physical_shift_trigger(
    runtime: *mut c_void,
) -> bool {
    if runtime.is_null() {
        return false;
    }
    let runtime = unsafe { &*(runtime.cast::<PassthruRuntime>()) };
    let Some(tx) = runtime.processing_tx.try_lock() else {
        return false;
    };
    tx.as_ref().is_some_and(|tx| {
        tx.try_send(kanata_state_machine::oskbd::KeyEvent::session_caps_word_trigger())
            .is_ok()
    })
}

/// How many engine states emit keyboard modifier `usage` right now; -1 when
/// the live config does not emit it as itself, -2 while the lock is held.
/// Read from the running engine, so a rejected reload cannot leave it stale.
#[cfg(feature = "passthru-output-spike")]
#[unsafe(no_mangle)]
pub extern "C" fn keypath_kanata_bridge_passthru_identity_modifier_owners(
    runtime: *mut c_void,
    usage: u32,
) -> i32 {
    use kanata_parser::keys::{OsCode, PageCode};
    if runtime.is_null() {
        return -1;
    }
    let runtime = unsafe { &*(runtime.cast::<PassthruRuntime>()) };
    let Ok(input) = OsCode::try_from(PageCode {
        page: 7,
        code: usage,
    }) else {
        return -1;
    };
    let Some(k) = runtime.runtime.try_lock() else {
        return -2;
    };
    if !kanata_state_machine::is_mapped_input(input)
        || !session_config::is_identity_modifier(&k.layout, &k.overrides, input)
    {
        return -1;
    }
    let key = kanata_keyberon::key_code::KeyCode::from(input);
    k.layout
        .b()
        .keycodes()
        .filter(|code| *code == key)
        .count()
        .min(255) as i32
}

#[cfg(all(feature = "passthru-output-spike", target_os = "macos"))]
#[unsafe(no_mangle)]
pub extern "C" fn keypath_kanata_bridge_passthru_is_input_mapped(page: u32, code: u32) -> bool {
    use kanata_parser::keys::{OsCode, PageCode};
    OsCode::try_from(PageCode { page, code }).is_ok_and(kanata_state_machine::is_mapped_input)
}

#[unsafe(no_mangle)]
pub extern "C" fn keypath_kanata_bridge_version() -> *const c_char {
    BRIDGE_VERSION.as_ptr().cast()
}

#[unsafe(no_mangle)]
pub extern "C" fn keypath_kanata_bridge_default_cfg_count() -> usize {
    kanata_state_machine::default_cfg().len()
}

#[unsafe(no_mangle)]
pub extern "C" fn keypath_kanata_bridge_validate_config(
    config_path: *const c_char,
    error_buffer: *mut c_char,
    error_buffer_len: usize,
) -> bool {
    let path = match parse_config_path(config_path, error_buffer, error_buffer_len) {
        Some(path) => path,
        None => return false,
    };

    match kanata_parser::cfg::new_from_file(Path::new(&path)) {
        Ok(_) => {
            write_error(error_buffer, error_buffer_len, "");
            true
        }
        Err(error) => {
            write_error(error_buffer, error_buffer_len, &error.to_string());
            false
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn keypath_kanata_bridge_create_runtime(
    config_path: *const c_char,
    error_buffer: *mut c_char,
    error_buffer_len: usize,
) -> *mut c_void {
    let path = match parse_config_path(config_path, error_buffer, error_buffer_len) {
        Some(path) => path,
        None => return std::ptr::null_mut(),
    };

    let args = kanata_state_machine::ValidatedArgs {
        paths: vec![PathBuf::from(path)],
        tcp_server_address: None,
        nodelay: true,
    };

    match kanata_state_machine::Kanata::new(&args) {
        Ok(runtime) => {
            write_error(error_buffer, error_buffer_len, "");
            Box::into_raw(Box::new(runtime)).cast()
        }
        Err(error) => {
            write_error(error_buffer, error_buffer_len, &error.to_string());
            std::ptr::null_mut()
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn keypath_kanata_bridge_runtime_layer_count(runtime: *const c_void) -> usize {
    if runtime.is_null() {
        return 0;
    }

    let runtime = unsafe { &*(runtime.cast::<kanata_state_machine::Kanata>()) };
    runtime.layer_info.len()
}

#[unsafe(no_mangle)]
pub extern "C" fn keypath_kanata_bridge_destroy_runtime(runtime: *mut c_void) {
    if runtime.is_null() {
        return;
    }

    unsafe {
        drop(Box::from_raw(
            runtime.cast::<kanata_state_machine::Kanata>(),
        ));
    }
}

#[cfg(feature = "passthru-output-spike")]
#[unsafe(no_mangle)]
pub extern "C" fn keypath_kanata_bridge_create_passthru_runtime(
    config_path: *const c_char,
    control_fd: i32,
    control_owner_pid: i32,
    control_owner_pid_version: u32,
    error_buffer: *mut c_char,
    error_buffer_len: usize,
) -> *mut c_void {
    use std::os::fd::{FromRawFd, OwnedFd};
    // Take ownership of the descriptor first, so every early return closes it.
    let control_listener = (control_fd >= 0).then(|| unsafe { OwnedFd::from_raw_fd(control_fd) });
    if control_listener.is_some() && control_owner_pid <= 0 {
        write_error(
            error_buffer,
            error_buffer_len,
            "engine control socket needs the owning app's PID",
        );
        return std::ptr::null_mut();
    }
    // No socket without the signature check: fail here, closing the socket.
    let control_requirement = if control_listener.is_some() {
        match peer_signature::own_designated_requirement() {
            Ok(requirement) => Some(requirement),
            Err(error) => {
                write_error(
                    error_buffer,
                    error_buffer_len,
                    &format!("engine control socket needs a signed app: {error}"),
                );
                return std::ptr::null_mut();
            }
        }
    } else {
        None
    };
    let path = match parse_config_path(config_path, error_buffer, error_buffer_len) {
        Some(path) => path,
        None => return std::ptr::null_mut(),
    };

    // No TCP port: the engine is reached only through the control socket (ADR-046).
    let args = kanata_state_machine::ValidatedArgs {
        paths: vec![PathBuf::from(path)],
        tcp_server_address: None,
        nodelay: true,
    };

    let (tx_kout, rx_kout) = mpsc::channel();
    match kanata_state_machine::Kanata::new_with_output_channel_and_input_policy(
        &args,
        Some(tx_kout),
        Some(session_input_policy),
    ) {
        Ok(runtime) => {
            write_error(error_buffer, error_buffer_len, "");
            Box::into_raw(Box::new(PassthruRuntime {
                runtime,
                output_rx: rx_kout,
                processing_tx: parking_lot::Mutex::new(None),
                control_listener: parking_lot::Mutex::new(control_listener),
                control_owner: (control_owner_pid, control_owner_pid_version),
                control_requirement,
                control_handle: parking_lot::Mutex::new(None),
                started: AtomicBool::new(false),
            }))
            .cast()
        }
        Err(error) => {
            write_error(error_buffer, error_buffer_len, &error.to_string());
            std::ptr::null_mut()
        }
    }
}

#[cfg(not(feature = "passthru-output-spike"))]
#[unsafe(no_mangle)]
pub extern "C" fn keypath_kanata_bridge_create_passthru_runtime(
    _config_path: *const c_char,
    control_fd: i32,
    _control_owner_pid: i32,
    _control_owner_pid_version: u32,
    error_buffer: *mut c_char,
    error_buffer_len: usize,
) -> *mut c_void {
    if control_fd >= 0 {
        drop(unsafe { <std::os::fd::OwnedFd as std::os::fd::FromRawFd>::from_raw_fd(control_fd) });
    }
    write_error(
        error_buffer,
        error_buffer_len,
        "passthru output spike feature is not enabled in this bridge build",
    );
    std::ptr::null_mut()
}

#[cfg(feature = "passthru-output-spike")]
#[unsafe(no_mangle)]
pub extern "C" fn keypath_kanata_bridge_destroy_passthru_runtime(runtime: *mut c_void) {
    if runtime.is_null() {
        return;
    }

    unsafe {
        drop(Box::from_raw(runtime.cast::<PassthruRuntime>()));
    }
}

#[cfg(not(feature = "passthru-output-spike"))]
#[unsafe(no_mangle)]
pub extern "C" fn keypath_kanata_bridge_destroy_passthru_runtime(_runtime: *mut c_void) {}

/// Stops accepting engine-control connections, removes the socket file and
/// closes the open ones. Called when the owning app exits.
#[cfg(feature = "passthru-output-spike")]
#[unsafe(no_mangle)]
pub extern "C" fn keypath_kanata_bridge_passthru_close_control(runtime: *mut c_void) {
    if runtime.is_null() {
        return;
    }
    let runtime = unsafe { &*(runtime.cast::<PassthruRuntime>()) };
    // Never handed to the server (the worker stopped before start): remove
    // the socket file here, since no ControlHandle exists to do it.
    if let Some(fd) = runtime.control_listener.lock().take() {
        let listener = std::os::unix::net::UnixListener::from(fd);
        if let Some(path) = listener
            .local_addr()
            .ok()
            .and_then(|addr| addr.as_pathname().map(Path::to_path_buf))
        {
            let _ = std::fs::remove_file(path);
        }
    }
    if let Some(handle) = runtime.control_handle.lock().as_ref() {
        handle.close();
    }
}

#[cfg(not(feature = "passthru-output-spike"))]
#[unsafe(no_mangle)]
pub extern "C" fn keypath_kanata_bridge_passthru_close_control(_runtime: *mut c_void) {}

#[cfg(feature = "passthru-output-spike")]
#[unsafe(no_mangle)]
pub extern "C" fn keypath_kanata_bridge_passthru_runtime_layer_count(
    runtime: *const c_void,
) -> usize {
    if runtime.is_null() {
        return 0;
    }

    let runtime = unsafe { &*(runtime.cast::<PassthruRuntime>()) };
    runtime.runtime.lock().layer_info.len()
}

#[cfg(not(feature = "passthru-output-spike"))]
#[unsafe(no_mangle)]
pub extern "C" fn keypath_kanata_bridge_passthru_runtime_layer_count(
    _runtime: *const c_void,
) -> usize {
    0
}

#[cfg(feature = "passthru-output-spike")]
#[unsafe(no_mangle)]
pub extern "C" fn keypath_kanata_bridge_passthru_try_recv_output(
    runtime: *mut c_void,
    value_out: *mut u64,
    page_out: *mut u32,
    code_out: *mut u32,
    error_buffer: *mut c_char,
    error_buffer_len: usize,
) -> i32 {
    if runtime.is_null() {
        write_error(
            error_buffer,
            error_buffer_len,
            "passthru runtime handle was null",
        );
        return -1;
    }

    let runtime = unsafe { &*(runtime.cast::<PassthruRuntime>()) };
    match runtime.output_rx.try_recv() {
        Ok(event) => {
            if !value_out.is_null() {
                unsafe {
                    *value_out = event.value;
                }
            }
            if !page_out.is_null() {
                unsafe {
                    *page_out = event.page;
                }
            }
            if !code_out.is_null() {
                unsafe {
                    *code_out = event.code;
                }
            }
            write_error(error_buffer, error_buffer_len, "");
            1
        }
        Err(mpsc::TryRecvError::Empty) => {
            write_error(error_buffer, error_buffer_len, "");
            0
        }
        Err(mpsc::TryRecvError::Disconnected) => {
            write_error(
                error_buffer,
                error_buffer_len,
                "passthru output channel disconnected",
            );
            -1
        }
    }
}

#[cfg(not(feature = "passthru-output-spike"))]
#[unsafe(no_mangle)]
pub extern "C" fn keypath_kanata_bridge_passthru_try_recv_output(
    _runtime: *mut c_void,
    _value_out: *mut u64,
    _page_out: *mut u32,
    _code_out: *mut u32,
    error_buffer: *mut c_char,
    error_buffer_len: usize,
) -> i32 {
    write_error(
        error_buffer,
        error_buffer_len,
        "passthru output spike feature is not enabled in this bridge build",
    );
    -1
}

#[cfg(feature = "passthru-output-spike")]
#[unsafe(no_mangle)]
pub extern "C" fn keypath_kanata_bridge_start_passthru_runtime(
    runtime: *mut c_void,
    error_buffer: *mut c_char,
    error_buffer_len: usize,
) -> bool {
    if runtime.is_null() {
        write_error(
            error_buffer,
            error_buffer_len,
            "passthru runtime handle was null",
        );
        return false;
    }

    let runtime = unsafe { &*(runtime.cast::<PassthruRuntime>()) };
    if runtime.started.load(Ordering::Acquire) {
        write_error(error_buffer, error_buffer_len, "");
        return true;
    }

    let (tx, rx) = std::sync::mpsc::sync_channel(100);
    // Held until the close handle is stored, so close_control (the owner-exit
    // watch, on another thread) cannot run between the two and find neither.
    let mut control_slot = runtime.control_listener.lock();
    let ntx = if let Some(fd) = control_slot.take() {
        // Only the control socket is served; the address is never bound.
        let mut server =
            kanata_state_machine::TcpServer::new(([127, 0, 0, 1], 0).into(), tx.clone())
                .with_policy(kanata_state_machine::tcp_server::ServerPolicy::session());
        // The control socket admits only the owning app, which shows typing in
        // its overlay, so the config need not opt in to keylogging events.
        runtime.runtime.lock().set_host_allows_keylogging(true);
        let listener = std::os::unix::net::UnixListener::from(fd);
        let (pid, pid_version) = runtime.control_owner;
        let mut check = kanata_state_machine::tcp_server::PeerCheck::new(
            unsafe { libc::getuid() },
            Some((pid, pid_version)),
        );
        if let Some(text) = runtime.control_requirement.as_deref() {
            // Parsed once; checked on every accept.
            let requirement = match peer_signature::Requirement::parse(text) {
                Ok(requirement) => Arc::new(requirement),
                Err(error) => {
                    drop(control_slot);
                    write_error(
                        error_buffer,
                        error_buffer_len,
                        &format!("engine control socket: {error}"),
                    );
                    return false;
                }
            };
            check =
                check.with_extra_check(Arc::new(move |peer| requirement.check(&peer.audit_token)));
        }
        let handle = server.start_unix(listener, check, runtime.runtime.clone());
        *runtime.control_handle.lock() = Some(handle);
        drop(control_slot);
        let (ntx, nrx) = std::sync::mpsc::sync_channel(100);
        kanata_state_machine::Kanata::start_notification_loop(nrx, server.connections);
        Some(ntx)
    } else {
        drop(control_slot);
        None
    };

    // Assign processing_tx BEFORE starting the processing loop so the channel
    // is available to send_input as soon as the loop thread begins.
    *runtime.processing_tx.lock() = Some(tx);

    // Intentionally avoid `Kanata::event_loop` in this passthrough spike path.
    // On macOS that would construct `KbdIn`, which still uses DriverKit input APIs
    // and can instantiate the pqrs client in the user-session host process.
    kanata_state_machine::Kanata::start_processing_loop(runtime.runtime.clone(), rx, ntx, true);
    runtime.started.store(true, Ordering::Release);
    write_error(error_buffer, error_buffer_len, "");
    true
}

#[cfg(not(feature = "passthru-output-spike"))]
#[unsafe(no_mangle)]
pub extern "C" fn keypath_kanata_bridge_start_passthru_runtime(
    _runtime: *mut c_void,
    error_buffer: *mut c_char,
    error_buffer_len: usize,
) -> bool {
    write_error(
        error_buffer,
        error_buffer_len,
        "passthru output spike feature is not enabled in this bridge build",
    );
    false
}

#[cfg(feature = "passthru-output-spike")]
#[unsafe(no_mangle)]
pub extern "C" fn keypath_kanata_bridge_passthru_send_input(
    runtime: *mut c_void,
    value: u64,
    page: u32,
    code: u32,
    error_buffer: *mut c_char,
    error_buffer_len: usize,
) -> bool {
    if runtime.is_null() {
        write_error(
            error_buffer,
            error_buffer_len,
            "passthru runtime handle was null",
        );
        return false;
    }

    let runtime = unsafe { &*(runtime.cast::<PassthruRuntime>()) };
    let tx_guard = runtime.processing_tx.lock();
    let Some(tx) = tx_guard.as_ref() else {
        write_error(
            error_buffer,
            error_buffer_len,
            "passthru runtime was not started",
        );
        return false;
    };

    // DriverKit's InputEvent conversion recognizes only physical down/up.
    // The session ABI carries explicit repeats, so decode its values here.
    let key_value = match value {
        0 => kanata_state_machine::oskbd::KeyValue::Release,
        1 => kanata_state_machine::oskbd::KeyValue::Press,
        2 => kanata_state_machine::oskbd::KeyValue::Repeat,
        _ => {
            write_error(
                error_buffer,
                error_buffer_len,
                "invalid session input value",
            );
            return false;
        }
    };
    let oscode =
        match kanata_state_machine::OsCode::try_from(kanata_state_machine::PageCode { page, code })
        {
            Ok(code) => code,
            Err(_) => {
                write_error(
                    error_buffer,
                    error_buffer_len,
                    "unrecognized session input usage",
                );
                return false;
            }
        };
    let key_event = kanata_state_machine::oskbd::KeyEvent::new(oscode, key_value);

    // A session event-tap callback must never wait for a full processing queue.
    // Let the host fail open if the engine falls behind instead of blocking the
    // WindowServer callback and losing its tap to a timeout.
    match tx.try_send(key_event) {
        Ok(()) => {
            write_error(error_buffer, error_buffer_len, "");
            true
        }
        Err(error) => {
            write_error(error_buffer, error_buffer_len, &error.to_string());
            false
        }
    }
}

#[cfg(not(feature = "passthru-output-spike"))]
#[unsafe(no_mangle)]
pub extern "C" fn keypath_kanata_bridge_passthru_send_input(
    _runtime: *mut c_void,
    _value: u64,
    _page: u32,
    _code: u32,
    error_buffer: *mut c_char,
    error_buffer_len: usize,
) -> bool {
    write_error(
        error_buffer,
        error_buffer_len,
        "passthru output spike feature is not enabled in this bridge build",
    );
    false
}

fn parse_config_path(
    config_path: *const c_char,
    error_buffer: *mut c_char,
    error_buffer_len: usize,
) -> Option<String> {
    if config_path.is_null() {
        write_error(error_buffer, error_buffer_len, "config path was null");
        return None;
    }

    match unsafe { CStr::from_ptr(config_path) }.to_str() {
        Ok(path) => Some(path.to_owned()),
        Err(_) => {
            write_error(
                error_buffer,
                error_buffer_len,
                "config path was not valid UTF-8",
            );
            None
        }
    }
}

fn write_error(buffer: *mut c_char, buffer_len: usize, message: &str) {
    if buffer.is_null() || buffer_len == 0 {
        return;
    }

    let bytes = message.as_bytes();
    let copy_len = bytes.len().min(buffer_len.saturating_sub(1));
    unsafe {
        std::ptr::copy_nonoverlapping(bytes.as_ptr(), buffer.cast::<u8>(), copy_len);
        *buffer.add(copy_len) = 0;
    }
}

#[cfg(all(test, feature = "passthru-output-spike", target_os = "macos"))]
mod tests {
    use super::*;
    use std::ffi::CString;
    use std::time::{Duration, Instant};

    /// Kanata's parser maintains process-wide mapping tables. Run this fixture
    /// in its own process so parallel/random test order cannot share them.
    #[test]
    fn physical_caps_word_fifo_and_modifier_sequencing() {
        const CHILD: &str = "KEYPATH_PHYSICAL_CAPS_TEST_CHILD";
        if std::env::var_os(CHILD).is_none() {
            let status = std::process::Command::new(std::env::current_exe().unwrap())
                .args([
                    "--exact",
                    "tests::physical_caps_word_fifo_and_modifier_sequencing",
                    "--nocapture",
                ])
                .env(CHILD, "1")
                .status()
                .unwrap();
            assert!(status.success());
            return;
        }
        use kanata_state_machine::oskbd::{KeyEvent, KeyValue};
        use kanata_state_machine::OsCode;
        let path = std::env::temp_dir().join(format!(
            "kp-physical-caps-{}-{}.kbd",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        for enabled in [false, true] {
            let action = if enabled {
                "(defvirtualkeys kp-physical-both-shift-caps-word (caps-word-custom-toggle 3000 (a b) (lsft rsft)))"
            } else {
                ""
            };
            std::fs::write(&path, format!("(defcfg process-unmapped-keys yes){action}(defsrc a b c)(deflayer base a b (tap-hold 200 200 c lctl))")).unwrap();
            let cfg = CString::new(path.to_str().unwrap()).unwrap();
            let mut error = vec![0 as c_char; 512];
            let handle = keypath_kanata_bridge_create_passthru_runtime(
                cfg.as_ptr(),
                -1,
                0,
                0,
                error.as_mut_ptr(),
                error.len(),
            );
            assert!(!handle.is_null(), "{}", read_error_buffer(&error));
            let runtime = unsafe { &*handle.cast::<PassthruRuntime>() };
            let (tx, rx) = std::sync::mpsc::sync_channel(8);
            *runtime.processing_tx.lock() = Some(tx);
            // An actual second Shift input precedes the trigger and immediate
            // typing follows it, all through the same bridge queue.
            assert!(keypath_kanata_bridge_passthru_send_input(
                handle,
                1,
                7,
                229,
                error.as_mut_ptr(),
                error.len()
            ));
            assert!(keypath_kanata_bridge_passthru_physical_shift_trigger(
                handle
            ));
            assert!(keypath_kanata_bridge_passthru_send_input(
                handle,
                0,
                7,
                229,
                error.as_mut_ptr(),
                error.len()
            ));
            for value in [1, 0] {
                assert!(keypath_kanata_bridge_passthru_send_input(
                    handle,
                    value,
                    7,
                    4,
                    error.as_mut_ptr(),
                    error.len()
                ));
            }
            {
                let mut k = runtime.runtime.lock();
                for ev in rx.try_iter() {
                    k.handle_input_event(&ev).unwrap();
                    k.tick_ms(10, &None).unwrap();
                }
                k.tick_ms(300, &None).unwrap();
                assert_eq!(k.caps_word.is_some(), enabled);
                assert!(k.is_modifier_sequencing_idle());
                assert_eq!(k.is_idle(), !enabled, "Caps Word must keep receiving ticks");
            }
            assert!(keypath_kanata_bridge_passthru_modifier_sequence_is_idle(
                handle
            ));
            assert_eq!(
                keypath_kanata_bridge_passthru_engine_is_idle(handle),
                !enabled
            );
            let outputs: Vec<_> = runtime.output_rx.try_iter().collect();
            let a = outputs
                .iter()
                .position(|e| e.page == 7 && e.code == 4 && e.value == 1)
                .unwrap();
            assert_eq!(
                outputs[..a]
                    .iter()
                    .any(|e| e.page == 7 && e.code == 225 && e.value == 1),
                enabled,
                "{outputs:?}"
            );
            // Repress toggles once; the command itself emits no physical key.
            assert!(keypath_kanata_bridge_passthru_physical_shift_trigger(
                handle
            ));
            let command = rx.try_recv().unwrap();
            {
                let mut k = runtime.runtime.lock();
                k.handle_input_event(&command).unwrap();
                k.tick_ms(10, &None).unwrap();
                assert!(k.caps_word.is_none());
                // Undecided holds still block native modifier sequencing.
                k.handle_input_event(&KeyEvent::new(OsCode::KEY_C, KeyValue::Press))
                    .unwrap();
                k.tick_ms(5, &None).unwrap();
                assert!(!k.is_modifier_sequencing_idle());
            }
            // Full queue and a held channel lock refuse without waiting.
            for _ in 0..8 {
                assert!(keypath_kanata_bridge_passthru_physical_shift_trigger(
                    handle
                ));
            }
            assert!(!keypath_kanata_bridge_passthru_physical_shift_trigger(
                handle
            ));
            {
                let _held = runtime.processing_tx.lock();
                assert!(!keypath_kanata_bridge_passthru_physical_shift_trigger(
                    handle
                ));
            }
            // Refusing optional activation must not poison ordinary keyboard
            // input. The worker discards the refusal, including with opt-in off.
            while rx.try_recv().is_ok() {}
            assert!(keypath_kanata_bridge_passthru_send_input(
                handle,
                1,
                7,
                4,
                error.as_mut_ptr(),
                error.len()
            ));
            let ordinary = rx.try_recv().unwrap();
            assert_eq!(ordinary.code, OsCode::KEY_A);
            assert_eq!(ordinary.value, KeyValue::Press);
            assert!(ordinary.session_virtual_key().is_none());
            keypath_kanata_bridge_destroy_passthru_runtime(handle);
        }
        // Exercise the production processing thread too: no wait between the
        // trigger and the first letter, and no manual tick between FIFO items.
        let cfg = CString::new(path.to_str().unwrap()).unwrap();
        let mut error = vec![0 as c_char; 512];
        let handle = keypath_kanata_bridge_create_passthru_runtime(
            cfg.as_ptr(),
            -1,
            0,
            0,
            error.as_mut_ptr(),
            error.len(),
        );
        assert!(!handle.is_null());
        assert!(keypath_kanata_bridge_start_passthru_runtime(
            handle,
            error.as_mut_ptr(),
            error.len()
        ));
        assert!(keypath_kanata_bridge_passthru_physical_shift_trigger(
            handle
        ));
        for value in [1, 0] {
            assert!(keypath_kanata_bridge_passthru_send_input(
                handle,
                value,
                7,
                4,
                error.as_mut_ptr(),
                error.len()
            ));
        }
        let runtime = unsafe { &*handle.cast::<PassthruRuntime>() };
        let mut shifted = false;
        loop {
            let event = runtime
                .output_rx
                .recv_timeout(Duration::from_secs(2))
                .unwrap();
            if event.page == 7 && event.code == 225 && event.value == 1 {
                shifted = true;
            }
            if event.page == 7 && event.code == 4 && event.value == 1 {
                assert!(shifted);
            }
            if event.page == 7 && event.code == 4 && event.value == 0 {
                break;
            }
        }
        // End the current word normally; a config reload need not cancel a
        // word already active before the setting was changed.
        for value in [1, 0] {
            assert!(keypath_kanata_bridge_passthru_send_input(
                handle,
                value,
                7,
                44,
                error.as_mut_ptr(),
                error.len()
            ));
        }
        loop {
            let event = runtime
                .output_rx
                .recv_timeout(Duration::from_secs(2))
                .unwrap();
            if event.page == 7 && event.code == 44 && event.value == 0 {
                break;
            }
        }
        assert!(runtime.runtime.lock().caps_word.is_none());
        // Removing the opt-in in a live reload must make a queued trigger a
        // no-op, rather than tapping a cached virtual-key index.
        std::fs::write(&path, "(defcfg process-unmapped-keys yes)(defsrc a b c)(deflayer base a b (tap-hold 200 200 c lctl))").unwrap();
        runtime.runtime.lock().request_live_reload();
        assert!(keypath_kanata_bridge_passthru_physical_shift_trigger(
            handle
        ));
        for value in [1, 0] {
            assert!(keypath_kanata_bridge_passthru_send_input(
                handle,
                value,
                7,
                4,
                error.as_mut_ptr(),
                error.len()
            ));
        }
        let mut shifted = false;
        loop {
            let event = runtime
                .output_rx
                .recv_timeout(Duration::from_secs(2))
                .unwrap();
            if event.page == 7 && event.code == 225 {
                shifted = event.value == 1;
            }
            if event.page == 7 && event.code == 4 && event.value == 1 {
                assert!(!shifted);
            }
            if event.page == 7 && event.code == 4 && event.value == 0 {
                break;
            }
        }
        assert!(runtime.runtime.lock().caps_word.is_none());
        keypath_kanata_bridge_destroy_passthru_runtime(handle);
        std::fs::remove_file(path).unwrap();
    }

    fn passthru_cfg_path() -> CString {
        let path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("../../External/kanata/cfg_samples/minimal.kbd");
        CString::new(path.to_str().expect("utf-8 path")).expect("cstring path")
    }

    fn passthru_emit_cfg_path() -> CString {
        let path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("../../External/kanata/cfg_samples/simple.kbd");
        CString::new(path.to_str().expect("utf-8 path")).expect("cstring path")
    }

    fn read_error_buffer(buffer: &[c_char]) -> String {
        unsafe { CStr::from_ptr(buffer.as_ptr()) }
            .to_string_lossy()
            .into_owned()
    }

    /// A started runtime whose engine control is a Unix socket this test bound.
    struct ControlFixture {
        handle: *mut c_void,
        socket: PathBuf,
        dir: PathBuf,
    }

    impl ControlFixture {
        fn start(owner: (i32, u32)) -> Self {
            Self::start_requiring(owner, None)
        }

        /// `requirement` replaces this process's own designated requirement.
        fn start_requiring(owner: (i32, u32), requirement: Option<&str>) -> Self {
            Self::start_with(owner, requirement, passthru_cfg_path())
        }

        fn start_with(owner: (i32, u32), requirement: Option<&str>, cfg: CString) -> Self {
            use std::os::fd::IntoRawFd;
            let dir = std::env::temp_dir().join(format!(
                "kp-ctl-{}-{}",
                std::process::id(),
                CONTROL_FIXTURE_ID.fetch_add(1, Ordering::Relaxed)
            ));
            std::fs::create_dir_all(&dir).unwrap();
            let socket = dir.join("e.sock");
            let listener = std::os::unix::net::UnixListener::bind(&socket).unwrap();
            let mut error = vec![0 as c_char; 512];
            let handle = keypath_kanata_bridge_create_passthru_runtime(
                cfg.as_ptr(),
                listener.into_raw_fd(),
                owner.0,
                owner.1,
                error.as_mut_ptr(),
                error.len(),
            );
            assert!(!handle.is_null(), "{}", read_error_buffer(&error));
            let runtime = unsafe { &mut *handle.cast::<PassthruRuntime>() };
            assert!(
                runtime.control_requirement.is_some(),
                "the signature check is always on"
            );
            if let Some(requirement) = requirement {
                runtime.control_requirement = Some(requirement.to_string());
            }
            assert!(
                keypath_kanata_bridge_start_passthru_runtime(
                    handle,
                    error.as_mut_ptr(),
                    error.len()
                ),
                "{}",
                read_error_buffer(&error)
            );
            Self {
                handle,
                socket,
                dir,
            }
        }

        fn connect(&self) -> std::os::unix::net::UnixStream {
            let stream = std::os::unix::net::UnixStream::connect(&self.socket).unwrap();
            stream
                .set_read_timeout(Some(Duration::from_secs(2)))
                .unwrap();
            stream
        }
    }

    impl Drop for ControlFixture {
        fn drop(&mut self) {
            keypath_kanata_bridge_passthru_close_control(self.handle);
            keypath_kanata_bridge_destroy_passthru_runtime(self.handle);
            let _ = std::fs::remove_dir_all(&self.dir);
        }
    }

    static CONTROL_FIXTURE_ID: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

    /// This process's PID and PID version, as a peer would present them.
    fn this_process() -> (i32, u32) {
        let (a, _b) = std::os::unix::net::UnixStream::pair().unwrap();
        let peer = kanata_state_machine::tcp_server::read_peer_identity(&a).unwrap();
        (peer.pid, peer.pid_version)
    }

    fn read_line(stream: &std::os::unix::net::UnixStream) -> std::io::Result<String> {
        use std::io::BufRead;
        let mut line = String::new();
        std::io::BufReader::new(stream).read_line(&mut line)?;
        Ok(line)
    }

    #[test]
    fn control_socket_serves_its_owner_and_refuses_session_restricted_commands() {
        use std::io::Write;
        let fixture = ControlFixture::start(this_process());
        let mut stream = fixture.connect();
        assert!(read_line(&stream).unwrap().contains("LayerChange"));

        writeln!(stream, "{{\"Hello\":{{}}}}").unwrap();
        let hello = read_line(&stream).unwrap();
        assert!(
            hello.contains("HelloOk") && hello.contains("key-input"),
            "{hello}"
        );
        assert!(!hello.contains("set-mouse"), "{hello}");

        writeln!(stream, "{{\"SetMouse\":{{\"x\":1,\"y\":1}}}}").unwrap();
        let refused = read_line(&stream).unwrap();
        assert!(refused.contains("not available"), "{refused}");
        writeln!(stream, "{{\"ReloadFile\":{{\"path\":\"/tmp/x.kbd\"}}}}").unwrap();
        let refused = read_line(&stream).unwrap();
        assert!(refused.contains("not available"), "{refused}");
    }

    /// The overlay subscribes to key input, which kanata refuses unless typing
    /// events are allowed. The bridge allows them on its control socket.
    #[test]
    fn control_socket_delivers_subscribed_key_input() {
        use std::io::Write;
        let fixture = ControlFixture::start(this_process());
        let mut stream = fixture.connect();
        assert!(read_line(&stream).unwrap().contains("LayerChange"));

        writeln!(stream, "{{\"Subscribe\":[\"KeyInput\"]}}").unwrap();
        // A refused subscription answers with an error; an accepted one is silent,
        // so wait until the server has handled it before sending input.
        writeln!(stream, "{{\"RequestCurrentLayerName\":{{}}}}").unwrap();
        let answer = read_line(&stream).unwrap();
        assert!(answer.contains("CurrentLayerName"), "{answer}");

        let mut error = vec![0 as c_char; 512];
        assert!(
            keypath_kanata_bridge_passthru_send_input(
                fixture.handle,
                1,
                7,
                4,
                error.as_mut_ptr(),
                error.len()
            ),
            "{}",
            read_error_buffer(&error)
        );
        let event = read_line(&stream).unwrap();
        assert!(
            event.contains("\"KeyInput\"") && event.contains("\"key\":\"a\""),
            "{event}"
        );
    }

    #[test]
    fn sequence_output_does_not_wait_for_the_subscriber_to_read() {
        use std::io::{BufRead, BufReader, Write};
        let path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("../../Tests/KeyPathTests/Integration/GoldenConfigs/sequences.kbd");
        let cfg = CString::new(path.to_str().unwrap()).unwrap();
        let fixture = ControlFixture::start_with(this_process(), None, cfg);
        let mut stream = fixture.connect();
        let mut lines = BufReader::new(stream.try_clone().unwrap()).lines();
        let mut read = || lines.next().unwrap().unwrap();
        assert!(read().contains("LayerChange"));
        writeln!(stream, "{{\"Hello\":{{}}}}").unwrap();
        let capabilities = read();
        assert!(capabilities.contains("seq-state-next-keys-v1"));
        assert!(capabilities.contains("seq-browse-v1"));
        writeln!(stream, "{{\"Subscribe\":[\"SeqState\",\"LayerChange\"]}}").unwrap();
        writeln!(stream, "{{\"RequestCurrentLayerName\":{{}}}}").unwrap();
        assert!(read().contains("CurrentLayerName"));

        // Queue F17, Space, N, H, H in one burst. The UI reads nothing while
        // Kanata resolves the one-shot navigation layer and delivers both keys.
        const F17: u32 = 108;
        const SPACE: u32 = 44;
        const H: u32 = 11;
        const N: u32 = 17;
        const F4: u32 = 61;
        const DOWN: u32 = 81;
        const UP: u32 = 82;
        const LEFT: u32 = 80;
        const RIGHT: u32 = 79;
        const ENTER: u32 = 40;
        const ESC: u32 = 41;
        let send = |keys: &[u32]| {
            let mut error = [0 as c_char; 512];
            for &code in keys {
                for value in [1, 0] {
                    assert!(
                        keypath_kanata_bridge_passthru_send_input(
                            fixture.handle,
                            value,
                            7,
                            code,
                            error.as_mut_ptr(),
                            error.len(),
                        ),
                        "{}",
                        read_error_buffer(&error)
                    );
                }
            }
        };
        let runtime = unsafe { &*fixture.handle.cast::<PassthruRuntime>() };
        let expect_taps = |codes: &[u32]| {
            for &code in codes {
                for value in [1, 0] {
                    loop {
                        let event = runtime
                            .output_rx
                            .recv_timeout(Duration::from_secs(2))
                            .unwrap();
                        // Kanata can forward key-up for the suppressed Space and N.
                        if matches!((event.value, event.page, event.code), (0, 7, SPACE | N)) {
                            continue;
                        }
                        assert_eq!((event.value, event.page, event.code), (value, 7, code));
                        break;
                    }
                }
            }
        };
        send(&[F17, SPACE, N, H, H]);
        expect_taps(&[LEFT, H]);

        for (phase, keys) in [
            ("Started", r#"["space"]"#),
            ("Advanced", r#"["n","p"]"#),
            ("Completed", "[]"),
        ] {
            let line = read();
            assert!(line.contains("\"SeqState\""), "{line}");
            assert!(line.contains(&format!("\"phase\":\"{phase}\"")), "{line}");
            assert!(line.contains(&format!("\"next_keys\":{keys}")), "{line}");
        }
        // The shortcut list needs completion before the destination layer,
        // even when the next press consumes that layer in the same burst.
        for layer in ["nav", "base"] {
            let line = read();
            assert!(line.contains("\"LayerChange\""), "{line}");
            assert!(line.contains(&format!("\"new\":\"{layer}\"")), "{line}");
        }

        // The host explicitly opts in to menu controls. Queue complete paths
        // again without letting the subscriber read any intermediate state.
        writeln!(
            stream,
            "{{\"Subscribe\":[\"SeqState\",\"SeqBrowse\",\"LayerChange\"]}}"
        )
        .unwrap();
        writeln!(stream, "{{\"RequestCurrentLayerName\":{{}}}}").unwrap();
        assert!(read().contains("CurrentLayerName"));
        let mut expect = |part: &str| {
            let line = read();
            assert!(line.contains(part), "expected {part} in {line}");
        };
        send(&[F17, SPACE, N, H, H]);
        expect_taps(&[LEFT, H]);
        expect(r#""branches":[0]"#);
        expect(r#""branches":[0]"#);
        expect(r#""layer":"nav""#);
        expect(r#""new":"nav""#);
        expect(r#""phase":"Completed""#);
        expect(r#""new":"base""#);

        send(&[F17, DOWN, RIGHT, RIGHT, LEFT, RIGHT, ENTER, H]);
        expect_taps(&[LEFT, H]);
        expect("Started");
        expect(r#""selected":0"#);
        expect(r#""next_keys":["n","p"]"#);
        expect(r#""layer":"nav""#);
        expect(r#""new":"nav""#);
        expect(r#""selected":0"#);
        expect(r#""new":"base""#);
        expect(r#""layer":"nav""#);
        expect(r#""new":"nav""#);
        expect("Completed");
        expect(r#""new":"base""#);

        send(&[F17, SPACE, UP, RIGHT, ENTER]);
        expect_taps(&[F4]);
        expect("Started");
        expect("Advanced");
        expect(r#""selected":1"#);
        expect(r#""selected":1"#);
        expect("Completed");
        send(&[F17, ESC, H, F17, SPACE, N, ESC, H]);
        expect_taps(&[H, H]);
        expect("Started");
        expect("Cancelled");
        expect("Started");
        expect("Advanced");
        expect(r#""layer":"nav""#);
        expect(r#""new":"nav""#);
        expect("Cancelled");
        expect(r#""new":"base""#);
    }

    /// A process with the owner's PID number but another PID version (the
    /// owner exited and the PID was reused) is closed before any byte.
    #[test]
    fn control_socket_refuses_a_reused_owner_pid_before_sending_anything() {
        use std::io::Read;
        let (pid, version) = this_process();
        let fixture = ControlFixture::start((pid, version.wrapping_add(1)));
        let mut stream = fixture.connect();
        let mut buffer = [0u8; 64];
        // Ok(0) is end of file: closed, not merely silent until the timeout.
        assert_eq!(
            stream.read(&mut buffer).expect("closed, not timed out"),
            0,
            "refused peer received data"
        );
    }

    /// ADR-046 phase 4: the right process, but code that does not satisfy the
    /// app's signature, is closed before any byte.
    #[test]
    fn control_socket_refuses_the_owner_process_when_its_code_does_not_match() {
        use std::io::Read;
        let fixture = ControlFixture::start_requiring(
            this_process(),
            Some(r#"identifier "com.example.not-keypath" and anchor apple generic"#),
        );
        let mut stream = fixture.connect();
        let mut buffer = [0u8; 64];
        assert_eq!(stream.read(&mut buffer).expect("closed, not timed out"), 0);
    }

    #[test]
    fn closing_control_removes_the_socket_and_drops_open_clients() {
        use std::io::Read;
        let fixture = ControlFixture::start(this_process());
        let mut stream = fixture.connect();
        assert!(read_line(&stream).unwrap().contains("LayerChange"));

        keypath_kanata_bridge_passthru_close_control(fixture.handle);

        assert!(!fixture.socket.exists(), "socket path still present");
        assert!(std::os::unix::net::UnixStream::connect(&fixture.socket).is_err());
        let mut rest = Vec::new();
        stream
            .read_to_end(&mut rest)
            .expect("dropped: end of file, not a timeout");
        assert!(!String::from_utf8_lossy(&rest).contains("KeyInput"));
    }

    /// The worker can stop between create and start; closing then must still
    /// remove the socket file.
    #[test]
    fn closing_control_before_start_removes_the_socket() {
        use std::os::fd::IntoRawFd;
        let dir = std::env::temp_dir().join(format!("kp-unstarted-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let socket = dir.join("e.sock");
        let listener = std::os::unix::net::UnixListener::bind(&socket).unwrap();
        let cfg = passthru_cfg_path();
        let mut error = vec![0 as c_char; 512];
        let (pid, version) = this_process();
        let handle = keypath_kanata_bridge_create_passthru_runtime(
            cfg.as_ptr(),
            listener.into_raw_fd(),
            pid,
            version,
            error.as_mut_ptr(),
            error.len(),
        );
        assert!(!handle.is_null(), "{}", read_error_buffer(&error));
        keypath_kanata_bridge_passthru_close_control(handle);
        assert!(!socket.exists());
        keypath_kanata_bridge_destroy_passthru_runtime(handle);
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn control_socket_without_an_owner_is_rejected() {
        use std::os::fd::IntoRawFd;
        let dir = std::env::temp_dir().join(format!("kp-noowner-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let listener = std::os::unix::net::UnixListener::bind(dir.join("e.sock")).unwrap();
        let cfg = passthru_cfg_path();
        let mut error = vec![0 as c_char; 512];
        let handle = keypath_kanata_bridge_create_passthru_runtime(
            cfg.as_ptr(),
            listener.into_raw_fd(),
            0,
            0,
            error.as_mut_ptr(),
            error.len(),
        );
        assert!(handle.is_null());
        assert!(read_error_buffer(&error).contains("owning app"));
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn passthru_virtual_switch_follows_control_socket_without_event_loop() {
        use kanata_keyberon::layout::State;
        use std::io::Write;

        let path = std::env::temp_dir().join(format!("keypath-switch-{}.kbd", std::process::id()));
        std::fs::write(&path, "(defvirtualkeys vk_test XX)(defalias kp-a (switch ((input virtual vk_test)) b break () a break))(defsrc a)(deflayer base @kp-a)").unwrap();
        let cfg_path = CString::new(path.to_str().unwrap()).unwrap();
        let mut error = vec![0 as c_char; 512];
        let usages = [4u32, 5];
        assert!(keypath_kanata_bridge_validate_session_config(
            cfg_path.as_ptr(),
            usages.as_ptr(),
            usages.len(),
            error.as_mut_ptr(),
            error.len()
        ));
        let fixture = ControlFixture::start_with(this_process(), None, cfg_path);
        let handle = fixture.handle;
        let runtime = unsafe { &*handle.cast::<PassthruRuntime>() };
        let mut stream = fixture.connect();
        assert!(read_line(&stream).unwrap().contains("LayerChange"));

        let output = |expected_value, expected_code| {
            let event = runtime
                .output_rx
                .recv_timeout(Duration::from_secs(2))
                .unwrap();
            assert_eq!(
                (event.value, event.page, event.code),
                (expected_value, 7, expected_code)
            );
        };
        let physical = |value| {
            let mut error = vec![0 as c_char; 512];
            assert!(keypath_kanata_bridge_passthru_send_input(
                handle,
                value,
                7,
                4,
                error.as_mut_ptr(),
                error.len()
            ));
        };
        // No frontmost-app signal uses the literal fallback.
        physical(1);
        output(1, 4);
        physical(0);
        output(0, 4);
        for (action, expected_active, expected_code) in [("Press", true, 5), ("Release", false, 4)]
        {
            writeln!(
                stream,
                "{{\"ActOnFakeKey\":{{\"name\":\"vk_test\",\"action\":\"{action}\"}}}}"
            )
            .unwrap();
            let deadline = Instant::now() + Duration::from_secs(2);
            loop {
                let k = runtime.runtime.lock();
                let index = k.virtual_keys["vk_test"] as u16;
                let active = k.layout.b().states.iter().any(|state| matches!(state, State::NoOpInput { coord } if *coord == (kanata_parser::cfg::FAKE_KEY_ROW, index)));
                if active == expected_active {
                    break;
                }
                drop(k);
                assert!(
                    Instant::now() < deadline,
                    "virtual {action} was not processed"
                );
                std::thread::yield_now();
            }
            // XX supplies condition state without emitting a synthetic key.
            assert!(matches!(
                runtime.output_rx.try_recv(),
                Err(mpsc::TryRecvError::Empty)
            ));
            physical(1);
            output(1, expected_code);
            physical(0);
            output(0, expected_code);
        }
        drop(stream);
        drop(fixture);
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn passthru_release_layer_restores_base_and_preserves_held_key_release() {
        use kanata_state_machine::oskbd::{KeyEvent, KeyValue};
        use kanata_state_machine::OsCode;

        let path =
            std::env::temp_dir().join(format!("keypath-release-layer-{}.kbd", std::process::id()));
        std::fs::write(
            &path,
            r#"
            (defsrc a b c esc)
            (deflayer base (multi lctl (layer-while-held nav)) b c esc)
            (deflayer nav _ d e (multi (release-layer nav) XX (push-msg "layer:base")))
        "#,
        )
        .unwrap();
        let cfg_path = CString::new(path.to_str().unwrap()).unwrap();
        let mut error = vec![0 as c_char; 512];
        let usages = [4u32, 5, 6, 7, 8, 41, 224];
        assert!(
            keypath_kanata_bridge_validate_session_config(
                cfg_path.as_ptr(),
                usages.as_ptr(),
                usages.len(),
                error.as_mut_ptr(),
                error.len()
            ),
            "{}",
            read_error_buffer(&error)
        );
        let handle = keypath_kanata_bridge_create_passthru_runtime(
            cfg_path.as_ptr(),
            -1,
            0,
            0,
            error.as_mut_ptr(),
            error.len(),
        );
        assert!(!handle.is_null(), "{}", read_error_buffer(&error));
        let runtime = unsafe { &*handle.cast::<PassthruRuntime>() };
        // Advance real Kanata with explicit ticks. This needs neither wall-clock
        // sleeps nor the macOS input event loop/DriverKit input backend.
        let input = |code, value| {
            let mut k = runtime.runtime.lock();
            k.handle_input_event(&KeyEvent::new(code, value)).unwrap();
            k.tick_ms(2, &None).unwrap();
        };
        let output = |value, code| {
            let event = runtime
                .output_rx
                .try_recv()
                .expect("expected emitted keyboard event");
            assert_eq!((event.value, event.page, event.code), (value, 7, code));
        };
        let layer = || {
            let k = runtime.runtime.lock();
            k.layer_info[k.layout.b().current_layer()].name.clone()
        };
        input(OsCode::KEY_A, KeyValue::Press);
        output(1, 224);
        assert_eq!(layer(), "nav");
        input(OsCode::KEY_B, KeyValue::Press);
        output(1, 7); // b maps to d while nav is held.
        input(OsCode::KEY_ESC, KeyValue::Press);
        assert_eq!(layer(), "base");
        assert!(matches!(
            runtime.output_rx.try_recv(),
            Err(mpsc::TryRecvError::Empty)
        ));
        {
            let k = runtime.runtime.lock();
            let held: Vec<_> = k.layout.b().keycodes().collect();
            assert!(held.contains(&kanata_keyberon::key_code::KeyCode::LCtrl));
            assert!(held.contains(&kanata_keyberon::key_code::KeyCode::D));
        }
        // A new physical key uses base even while the former layer activator
        // and a nav-mapped key remain physically held.
        input(OsCode::KEY_C, KeyValue::Press);
        output(1, 6);
        input(OsCode::KEY_C, KeyValue::Release);
        output(0, 6);
        input(OsCode::KEY_ESC, KeyValue::Release);
        assert!(matches!(
            runtime.output_rx.try_recv(),
            Err(mpsc::TryRecvError::Empty)
        ));
        input(OsCode::KEY_B, KeyValue::Release);
        output(0, 7); // Release the original nav output, not base b.
        input(OsCode::KEY_A, KeyValue::Release);
        output(0, 224);
        assert_eq!(runtime.runtime.lock().layout.b().keycodes().count(), 0);
        assert!(matches!(
            runtime.output_rx.try_recv(),
            Err(mpsc::TryRecvError::Empty)
        ));
        keypath_kanata_bridge_destroy_passthru_runtime(handle);
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn advanced_actions_emit_native_caps_press_and_release_without_stuck_keys() {
        use kanata_state_machine::oskbd::{KeyEvent, KeyValue};
        let cases = [
            ("direct", "", "caps", 2),
            ("tap_hold", "", "(tap-hold 30 30 esc caps)", 60),
            ("macro", "", "(macro caps)", 60),
            ("tap_dance", "", "(tap-dance 30 (caps esc))", 2),
            ("multi", "", "(multi caps lctl)", 2),
            (
                "chord",
                "(defchords grp 30 (x y) caps)",
                "(chord grp x) (chord grp y)",
                60,
            ),
        ];
        for (name, prefix, action, hold_ms) in cases {
            let path = std::env::temp_dir()
                .join(format!("keypath-caps-{name}-{}.kbd", std::process::id()));
            let source = if name == "chord" { "caps a" } else { "caps" };
            std::fs::write(
                &path,
                format!("{prefix}(defsrc {source})(deflayer base {action})"),
            )
            .unwrap();
            let cfg_path = CString::new(path.to_str().unwrap()).unwrap();
            let mut error = vec![0 as c_char; 512];
            let handle = keypath_kanata_bridge_create_passthru_runtime(
                cfg_path.as_ptr(),
                -1,
                0,
                0,
                error.as_mut_ptr(),
                error.len(),
            );
            assert!(!handle.is_null(), "{name}: {}", read_error_buffer(&error));
            let runtime = unsafe { &*handle.cast::<PassthruRuntime>() };
            {
                let mut k = runtime.runtime.lock();
                let caps = kanata_state_machine::str_to_oscode("caps").unwrap();
                k.handle_input_event(&KeyEvent::new(caps, KeyValue::Press))
                    .unwrap();
                let a = kanata_state_machine::str_to_oscode("a").unwrap();
                if name == "chord" {
                    k.handle_input_event(&KeyEvent::new(a, KeyValue::Press))
                        .unwrap();
                }
                k.tick_ms(hold_ms, &None).unwrap();
                k.handle_input_event(&KeyEvent::new(caps, KeyValue::Release))
                    .unwrap();
                if name == "chord" {
                    k.handle_input_event(&KeyEvent::new(a, KeyValue::Release))
                        .unwrap();
                }
                k.tick_ms(100, &None).unwrap();
                assert_eq!(k.layout.b().keycodes().count(), 0, "{name}: stuck output");
            }
            let events: Vec<_> = runtime.output_rx.try_iter().collect();
            assert!(
                !events.iter().any(|e| e.page == 7 && e.code == 109),
                "{name}: leaked F18"
            );
            let caps_events: Vec<_> = events
                .iter()
                .filter(|e| e.page == 7 && e.code == 57)
                .map(|e| e.value)
                .collect();
            // Legacy chords can emit duplicate releases; the native latch ignores
            // them. Exactly one press must toggle, followed only by releases.
            assert_eq!(caps_events.first(), Some(&1), "{name}: native Caps press");
            assert!(
                caps_events.len() >= 2 && caps_events[1..].iter().all(|value| *value == 0),
                "{name}: unbalanced Caps output {caps_events:?}"
            );
            keypath_kanata_bridge_destroy_passthru_runtime(handle);
            std::fs::remove_file(path).unwrap();
        }
    }

    #[test]
    fn chords_v2_two_shifts_toggle_caps_once_and_release_cleanly() {
        use kanata_state_machine::oskbd::{KeyEvent, KeyValue};
        use kanata_state_machine::OsCode;

        let path =
            std::env::temp_dir().join(format!("keypath-chordsv2-{}.kbd", std::process::id()));
        std::fs::write(&path, "(defcfg concurrent-tap-hold yes)(defchordsv2 (lsft rsft) caps 50 all-released ())(defsrc caps lsft rsft)(deflayer base esc lsft rsft)").unwrap();
        let cfg_path = CString::new(path.to_str().unwrap()).unwrap();
        let mut error = vec![0 as c_char; 512];
        let usages = [41u32, 57, 225, 229];
        assert!(
            keypath_kanata_bridge_validate_session_config_with_managed_caps(
                cfg_path.as_ptr(),
                usages.as_ptr(),
                usages.len(),
                true,
                error.as_mut_ptr(),
                error.len()
            ),
            "{}",
            read_error_buffer(&error)
        );
        let handle = keypath_kanata_bridge_create_passthru_runtime(
            cfg_path.as_ptr(),
            -1,
            0,
            0,
            error.as_mut_ptr(),
            error.len(),
        );
        assert!(!handle.is_null(), "{}", read_error_buffer(&error));
        let runtime = unsafe { &*handle.cast::<PassthruRuntime>() };
        {
            let mut k = runtime.runtime.lock();
            k.handle_input_event(&KeyEvent::new(OsCode::KEY_LEFTSHIFT, KeyValue::Press))
                .unwrap();
            k.tick_ms(5, &None).unwrap();
            k.handle_input_event(&KeyEvent::new(OsCode::KEY_RIGHTSHIFT, KeyValue::Press))
                .unwrap();
            k.tick_ms(10, &None).unwrap();
            k.handle_input_event(&KeyEvent::new(OsCode::KEY_LEFTSHIFT, KeyValue::Release))
                .unwrap();
            k.tick_ms(5, &None).unwrap();
            k.handle_input_event(&KeyEvent::new(OsCode::KEY_RIGHTSHIFT, KeyValue::Release))
                .unwrap();
            k.tick_ms(100, &None).unwrap();
            // Reverse order and release order must make a second, independent pulse.
            k.handle_input_event(&KeyEvent::new(OsCode::KEY_RIGHTSHIFT, KeyValue::Press))
                .unwrap();
            k.tick_ms(5, &None).unwrap();
            k.handle_input_event(&KeyEvent::new(OsCode::KEY_LEFTSHIFT, KeyValue::Press))
                .unwrap();
            k.tick_ms(10, &None).unwrap();
            k.handle_input_event(&KeyEvent::new(OsCode::KEY_RIGHTSHIFT, KeyValue::Release))
                .unwrap();
            k.tick_ms(5, &None).unwrap();
            k.handle_input_event(&KeyEvent::new(OsCode::KEY_LEFTSHIFT, KeyValue::Release))
                .unwrap();
            k.tick_ms(100, &None).unwrap();
            // A single participant that times out must not activate the chord.
            k.handle_input_event(&KeyEvent::new(OsCode::KEY_LEFTSHIFT, KeyValue::Press))
                .unwrap();
            k.tick_ms(100, &None).unwrap();
            k.handle_input_event(&KeyEvent::new(OsCode::KEY_LEFTSHIFT, KeyValue::Release))
                .unwrap();
            k.tick_ms(100, &None).unwrap();
            assert_eq!(
                k.layout.b().keycodes().count(),
                0,
                "chord left held outputs"
            );
        }
        let events: Vec<_> = runtime.output_rx.try_iter().collect();
        let caps: Vec<_> = events
            .iter()
            .filter(|e| e.page == 7 && e.code == 57)
            .map(|e| e.value)
            .collect();
        assert_eq!(
            caps,
            vec![1, 0, 1, 0],
            "two shift chords must make one Caps pulse each: {events:?}"
        );
        assert!(
            !events.iter().any(|e| e.page == 7 && e.code == 109),
            "F18 leaked"
        );
        keypath_kanata_bridge_destroy_passthru_runtime(handle);
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn chords_v2_overlapping_candidates_select_only_completed_chord() {
        use kanata_state_machine::oskbd::{KeyEvent, KeyValue};
        use kanata_state_machine::OsCode;
        let path = std::env::temp_dir().join(format!("keypath-overlap-{}.kbd", std::process::id()));
        std::fs::write(&path, "(defcfg concurrent-tap-hold yes)(defchordsv2 (a b) caps 50 all-released () (a c) esc 50 all-released ())(defsrc caps a b c)(deflayer base esc a b c)").unwrap();
        let cfg_path = CString::new(path.to_str().unwrap()).unwrap();
        let mut error = vec![0 as c_char; 512];
        let usages = [4u32, 5, 6, 41, 57];
        assert!(
            keypath_kanata_bridge_validate_session_config_with_managed_caps(
                cfg_path.as_ptr(),
                usages.as_ptr(),
                usages.len(),
                true,
                error.as_mut_ptr(),
                error.len()
            ),
            "{}",
            read_error_buffer(&error)
        );
        let handle = keypath_kanata_bridge_create_passthru_runtime(
            cfg_path.as_ptr(),
            -1,
            0,
            0,
            error.as_mut_ptr(),
            error.len(),
        );
        assert!(!handle.is_null(), "{}", read_error_buffer(&error));
        let runtime = unsafe { &*handle.cast::<PassthruRuntime>() };
        {
            let mut k = runtime.runtime.lock();
            for second in [OsCode::KEY_B, OsCode::KEY_C] {
                k.handle_input_event(&KeyEvent::new(OsCode::KEY_A, KeyValue::Press))
                    .unwrap();
                k.tick_ms(5, &None).unwrap();
                k.handle_input_event(&KeyEvent::new(second, KeyValue::Press))
                    .unwrap();
                k.tick_ms(10, &None).unwrap();
                k.handle_input_event(&KeyEvent::new(second, KeyValue::Release))
                    .unwrap();
                k.tick_ms(5, &None).unwrap();
                k.handle_input_event(&KeyEvent::new(OsCode::KEY_A, KeyValue::Release))
                    .unwrap();
                k.tick_ms(100, &None).unwrap();
                assert_eq!(k.layout.b().keycodes().count(), 0);
            }
        }
        let events: Vec<_> = runtime.output_rx.try_iter().collect();
        let caps: Vec<_> = events
            .iter()
            .filter(|e| e.page == 7 && e.code == 57)
            .map(|e| e.value)
            .collect();
        let esc: Vec<_> = events
            .iter()
            .filter(|e| e.page == 7 && e.code == 41)
            .map(|e| e.value)
            .collect();
        assert_eq!(
            caps,
            vec![1, 0],
            "A+B should activate only Caps: {events:?}"
        );
        assert_eq!(
            esc,
            vec![1, 0],
            "A+C should activate only Escape: {events:?}"
        );
        keypath_kanata_bridge_destroy_passthru_runtime(handle);
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn chords_v2_remain_balanced_while_a_tap_hold_is_active() {
        use kanata_state_machine::oskbd::{KeyEvent, KeyValue};
        use kanata_state_machine::OsCode;
        let path =
            std::env::temp_dir().join(format!("keypath-chord-taphold-{}.kbd", std::process::id()));
        std::fs::write(&path, "(defcfg concurrent-tap-hold yes)(defchordsv2 (lsft rsft) caps 50 all-released ())(defsrc caps lsft rsft a)(deflayer base esc lsft rsft (tap-hold 30 30 a lctl))").unwrap();
        let cfg_path = CString::new(path.to_str().unwrap()).unwrap();
        let mut error = vec![0 as c_char; 512];
        let usages = [4u32, 41, 57, 224, 225, 229];
        assert!(
            keypath_kanata_bridge_validate_session_config_with_managed_caps(
                cfg_path.as_ptr(),
                usages.as_ptr(),
                usages.len(),
                true,
                error.as_mut_ptr(),
                error.len()
            ),
            "{}",
            read_error_buffer(&error)
        );
        let handle = keypath_kanata_bridge_create_passthru_runtime(
            cfg_path.as_ptr(),
            -1,
            0,
            0,
            error.as_mut_ptr(),
            error.len(),
        );
        assert!(!handle.is_null(), "{}", read_error_buffer(&error));
        let runtime = unsafe { &*handle.cast::<PassthruRuntime>() };
        {
            let mut k = runtime.runtime.lock();
            k.handle_input_event(&KeyEvent::new(OsCode::KEY_A, KeyValue::Press))
                .unwrap();
            k.tick_ms(60, &None).unwrap();
            k.handle_input_event(&KeyEvent::new(OsCode::KEY_LEFTSHIFT, KeyValue::Press))
                .unwrap();
            k.tick_ms(5, &None).unwrap();
            k.handle_input_event(&KeyEvent::new(OsCode::KEY_RIGHTSHIFT, KeyValue::Press))
                .unwrap();
            k.tick_ms(10, &None).unwrap();
            k.handle_input_event(&KeyEvent::new(OsCode::KEY_LEFTSHIFT, KeyValue::Release))
                .unwrap();
            k.tick_ms(5, &None).unwrap();
            k.handle_input_event(&KeyEvent::new(OsCode::KEY_RIGHTSHIFT, KeyValue::Release))
                .unwrap();
            k.tick_ms(100, &None).unwrap();
            k.handle_input_event(&KeyEvent::new(OsCode::KEY_A, KeyValue::Release))
                .unwrap();
            k.tick_ms(100, &None).unwrap();
            assert_eq!(
                k.layout.b().keycodes().count(),
                0,
                "tap-hold/chord left output held"
            );
        }
        let events: Vec<_> = runtime.output_rx.try_iter().collect();
        let values = |code| {
            events
                .iter()
                .filter(|e| e.page == 7 && e.code == code)
                .map(|e| e.value)
                .collect::<Vec<_>>()
        };
        assert_eq!(
            values(57),
            vec![1, 0],
            "Caps chord while tap-hold active: {events:?}"
        );
        assert_eq!(
            values(224),
            vec![1, 0],
            "Control hold must release: {events:?}"
        );
        assert!(
            !events.iter().any(|e| e.page == 7 && e.code == 109),
            "F18 leaked"
        );
        keypath_kanata_bridge_destroy_passthru_runtime(handle);
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn managed_caps_input_drives_advanced_actions() {
        use kanata_state_machine::oskbd::{KeyEvent, KeyValue};
        let cases: [(&str, &str, &[(&str, bool, u16)], &[u32]); 8] = [
            ("remap", "(defsrc caps)(deflayer base esc)", &[("caps", true, 5), ("caps", false, 50)], &[41]),
            ("tap_hold_tap", "(defsrc caps)(deflayer base (tap-hold 30 30 esc lctl))", &[("caps", true, 5), ("caps", false, 50)], &[41]),
            ("tap_hold_hold", "(defsrc caps)(deflayer base (tap-hold 30 30 esc lctl))", &[("caps", true, 60), ("caps", false, 50)], &[224]),
            ("macro", "(defsrc caps)(deflayer base (macro a b))", &[("caps", true, 100), ("caps", false, 100)], &[4, 5]),
            ("tap_dance", "(defsrc caps)(deflayer base (tap-dance 30 (esc a)))", &[("caps", true, 5), ("caps", false, 100)], &[41]),
            ("tap_dance_double", "(defsrc caps)(deflayer base (tap-dance 30 (esc a)))", &[("caps", true, 5), ("caps", false, 5), ("caps", true, 5), ("caps", false, 100)], &[4]),
            ("legacy_chord", "(defchords grp 50 (x y) b)(defsrc caps a)(deflayer base (chord grp x) (chord grp y))", &[("caps", true, 5), ("a", true, 60), ("caps", false, 5), ("a", false, 100)], &[5]),
            ("chordsv2", "(defcfg concurrent-tap-hold yes)(defchordsv2 (caps a) b 50 all-released ())(defsrc caps a)(deflayer base esc a)", &[("caps", true, 5), ("a", true, 10), ("caps", false, 5), ("a", false, 100)], &[5]),
        ];
        for (name, config, steps, expected_presses) in cases {
            let path = std::env::temp_dir().join(format!(
                "keypath-caps-input-{name}-{}.kbd",
                std::process::id()
            ));
            std::fs::write(&path, config).unwrap();
            let cfg_path = CString::new(path.to_str().unwrap()).unwrap();
            let mut error = vec![0 as c_char; 512];
            let usages = [4u32, 5, 41, 57, 224];
            assert!(
                keypath_kanata_bridge_validate_session_config_with_managed_caps(
                    cfg_path.as_ptr(),
                    usages.as_ptr(),
                    usages.len(),
                    true,
                    error.as_mut_ptr(),
                    error.len()
                ),
                "{name}: {}",
                read_error_buffer(&error)
            );
            let handle = keypath_kanata_bridge_create_passthru_runtime(
                cfg_path.as_ptr(),
                -1,
                0,
                0,
                error.as_mut_ptr(),
                error.len(),
            );
            assert!(!handle.is_null(), "{name}: {}", read_error_buffer(&error));
            let runtime = unsafe { &*handle.cast::<PassthruRuntime>() };
            {
                let mut k = runtime.runtime.lock();
                for &(key, down, delay_ms) in steps {
                    let code = kanata_state_machine::str_to_oscode(key).unwrap();
                    let value = if down {
                        KeyValue::Press
                    } else {
                        KeyValue::Release
                    };
                    k.handle_input_event(&KeyEvent::new(code, value)).unwrap();
                    k.tick_ms(delay_ms.into(), &None).unwrap();
                }
                k.tick_ms(100, &None).unwrap();
                assert_eq!(k.layout.b().keycodes().count(), 0, "{name}: stuck output");
            }
            let events: Vec<_> = runtime.output_rx.try_iter().collect();
            assert!(
                !events.iter().any(|e| e.page == 7 && e.code == 109),
                "{name}: leaked F18"
            );
            let pressed: Vec<u32> = events
                .iter()
                .filter(|e| e.page == 7 && e.value == 1)
                .map(|e| e.code)
                .collect();
            assert_eq!(pressed, expected_presses, "{name}: {events:?}");
            keypath_kanata_bridge_destroy_passthru_runtime(handle);
            std::fs::remove_file(path).unwrap();
        }
    }

    #[test]
    fn create_passthru_runtime_returns_handle_and_empty_output_queue() {
        let cfg_path = passthru_cfg_path();
        let mut error_buffer = vec![0 as c_char; 512];

        let runtime = keypath_kanata_bridge_create_passthru_runtime(
            cfg_path.as_ptr(),
            -1,
            0,
            0,
            error_buffer.as_mut_ptr(),
            error_buffer.len(),
        );

        assert!(
            !runtime.is_null(),
            "expected passthru runtime, got error: {}",
            read_error_buffer(&error_buffer)
        );

        let mut value = 99u64;
        let mut page = 99u32;
        let mut code = 99u32;
        let recv_status = keypath_kanata_bridge_passthru_try_recv_output(
            runtime,
            &mut value,
            &mut page,
            &mut code,
            error_buffer.as_mut_ptr(),
            error_buffer.len(),
        );

        assert_eq!(
            recv_status,
            0,
            "unexpected error: {}",
            read_error_buffer(&error_buffer)
        );
        assert_eq!(read_error_buffer(&error_buffer), "");
        assert_eq!(value, 99);
        assert_eq!(page, 99);
        assert_eq!(code, 99);

        keypath_kanata_bridge_destroy_passthru_runtime(runtime);
    }

    #[test]
    fn passthru_runtime_processes_injected_input_without_event_loop() {
        let cfg_path = passthru_emit_cfg_path();
        let mut error_buffer = vec![0 as c_char; 512];

        let runtime = keypath_kanata_bridge_create_passthru_runtime(
            cfg_path.as_ptr(),
            -1,
            0,
            0,
            error_buffer.as_mut_ptr(),
            error_buffer.len(),
        );
        assert!(
            !runtime.is_null(),
            "expected passthru runtime, got error: {}",
            read_error_buffer(&error_buffer)
        );

        assert!(keypath_kanata_bridge_start_passthru_runtime(
            runtime,
            error_buffer.as_mut_ptr(),
            error_buffer.len(),
        ));
        assert_eq!(read_error_buffer(&error_buffer), "");

        let page_code = kanata_state_machine::PageCode::try_from(
            kanata_state_machine::str_to_oscode("a").unwrap(),
        )
        .expect("page code");
        assert!(keypath_kanata_bridge_passthru_send_input(
            runtime,
            1,
            page_code.page,
            page_code.code,
            error_buffer.as_mut_ptr(),
            error_buffer.len(),
        ));
        assert_eq!(read_error_buffer(&error_buffer), "");

        let mut value = 0u64;
        let mut page = 0u32;
        let mut code = 0u32;
        let deadline = Instant::now() + Duration::from_millis(250);
        let mut recv_status = 0;
        while Instant::now() < deadline {
            recv_status = keypath_kanata_bridge_passthru_try_recv_output(
                runtime,
                &mut value,
                &mut page,
                &mut code,
                error_buffer.as_mut_ptr(),
                error_buffer.len(),
            );
            if recv_status != 0 {
                break;
            }
            std::thread::sleep(Duration::from_millis(10));
        }

        assert_eq!(
            recv_status,
            1,
            "unexpected error: {}",
            read_error_buffer(&error_buffer)
        );
        assert_eq!(value, 1);
        assert_eq!(page, page_code.page);
        assert_eq!(code, page_code.code);

        for expected in [2u64, 0u64] {
            assert!(keypath_kanata_bridge_passthru_send_input(
                runtime,
                expected,
                page_code.page,
                page_code.code,
                error_buffer.as_mut_ptr(),
                error_buffer.len(),
            ));
            let deadline = Instant::now() + Duration::from_millis(250);
            let mut status = 0;
            while Instant::now() < deadline {
                status = keypath_kanata_bridge_passthru_try_recv_output(
                    runtime,
                    &mut value,
                    &mut page,
                    &mut code,
                    error_buffer.as_mut_ptr(),
                    error_buffer.len(),
                );
                if status != 0 {
                    break;
                }
                std::thread::sleep(Duration::from_millis(1));
            }
            assert_eq!(status, 1);
            assert_eq!(
                (value, page, code),
                (expected, page_code.page, page_code.code)
            );
        }
        assert!(!keypath_kanata_bridge_passthru_send_input(
            runtime,
            3,
            page_code.page,
            page_code.code,
            error_buffer.as_mut_ptr(),
            error_buffer.len(),
        ));

        keypath_kanata_bridge_destroy_passthru_runtime(runtime);
    }
}

#[cfg(all(test, target_os = "macos"))]
mod managed_caps_admission_tests {
    use super::*;
    use std::ffi::CString;

    #[test]
    fn additive_managed_caps_api_preserves_legacy_result_and_reports_failures() {
        let path =
            std::env::temp_dir().join(format!("keypath-managed-caps-{}.kbd", std::process::id()));
        let c_path = CString::new(path.to_str().unwrap()).unwrap();
        let usages = [4, 41, 224];
        let mut error = [0 as c_char; 256];
        std::fs::write(&path, "(defsrc caps)(deflayer base esc)").unwrap();
        assert!(!keypath_kanata_bridge_validate_session_config(
            c_path.as_ptr(),
            usages.as_ptr(),
            usages.len(),
            error.as_mut_ptr(),
            error.len()
        ));
        assert!(
            !keypath_kanata_bridge_validate_session_config_with_managed_caps(
                c_path.as_ptr(),
                usages.as_ptr(),
                usages.len(),
                false,
                error.as_mut_ptr(),
                error.len()
            )
        );
        assert!(
            keypath_kanata_bridge_validate_session_config_with_managed_caps(
                c_path.as_ptr(),
                usages.as_ptr(),
                usages.len(),
                true,
                error.as_mut_ptr(),
                error.len()
            )
        );
        assert_eq!(error[0], 0);
        std::fs::write(&path, "(defsrc caps)(deflayer base (macro f18))").unwrap();
        assert!(
            !keypath_kanata_bridge_validate_session_config_with_managed_caps(
                c_path.as_ptr(),
                usages.as_ptr(),
                usages.len(),
                true,
                error.as_mut_ptr(),
                error.len()
            )
        );
        assert!(unsafe { CStr::from_ptr(error.as_ptr()) }
            .to_str()
            .unwrap()
            .contains("unsafe for managed Caps Lock"));
        std::fs::write(&path, "(invalid").unwrap();
        assert!(
            !keypath_kanata_bridge_validate_session_config_with_managed_caps(
                c_path.as_ptr(),
                usages.as_ptr(),
                usages.len(),
                true,
                error.as_mut_ptr(),
                error.len()
            )
        );
        assert!(unsafe { CStr::from_ptr(error.as_ptr()) }
            .to_str()
            .unwrap()
            .contains("could not be parsed"));
        std::fs::remove_file(path).unwrap();
    }
}
