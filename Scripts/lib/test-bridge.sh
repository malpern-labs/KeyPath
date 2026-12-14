#!/usr/bin/env bash
# Configuration tests must exercise parsed admission, never the Xcode host's
# nonexistent app bundle. Keep explicit fixtures explicit (including failures).
keypath_prepare_test_bridge() {
    local root="$1"
    if [[ -z "${KEYPATH_SESSION_TEST_BRIDGE_PATH:-}" ]]; then
        if [[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == self-hosted && -n "${KEYPATH_CI_BRIDGE_CACHE:-}" ]]; then
            (cd "$root" && python3 Scripts/ci/test-bridge-cache.py "$KEYPATH_CI_BRIDGE_CACHE") || return $?
            export KEYPATH_SESSION_TEST_BRIDGE_PATH="$root/build/ci-test-bridge/libkeypath_kanata_host_bridge.dylib"
        elif [[ -z "${CI:-}${GITHUB_ACTIONS:-}${RUNNER_ENVIRONMENT:-}" && -n "${HOME:-}" &&
                "${KEYPATH_LOCAL_BRIDGE_CACHE:-1}" == 1 && -z "${KEYPATH_KANATA_HOST_BRIDGE_FEATURES:-}${CARGO_TARGET_DIR:-}" ]]; then
            (
                cd "$root" || exit 1
                source Scripts/lib/submodules.sh || exit 1
                keypath_ensure_kanata_submodule "$PWD" || exit 1
                python3 Scripts/ci/test-bridge-cache.py --local
            ) || return $?
            export KEYPATH_SESSION_TEST_BRIDGE_PATH="$root/build/ci-test-bridge/libkeypath_kanata_host_bridge.dylib"
        else
            (cd "$root" && "$root/Scripts/build-kanata-host-bridge.sh") || return $?
            export KEYPATH_SESSION_TEST_BRIDGE_PATH="$root/build/kanata-host-bridge/libkeypath_kanata_host_bridge.dylib"
        fi
    fi
    if [[ ! -f "$KEYPATH_SESSION_TEST_BRIDGE_PATH" ]]; then
        echo "Missing test bridge: $KEYPATH_SESSION_TEST_BRIDGE_PATH" >&2
        return 1
    fi
}
