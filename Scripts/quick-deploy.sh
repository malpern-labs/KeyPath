#!/bin/bash
# Quick deploy for development: build, copy to /Applications, sign locally, restart.
# This intentionally does not notarize. By default it builds only the KeyPath app
# product for UI iteration; set KEYPATH_QUICK_DEPLOY_BUILD_SCOPE=full to refresh
# companion binaries such as keypath-cli.
#
# Features:
# - Lock-based concurrency control (skips if another build is running)
# - Build time instrumentation (logs to .build/build-stats.log)
# - Cancellation tracking
#
# Prerequisites: Run ./build.sh once to create the initial app bundle structure

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" >/dev/null && pwd)
PROJECT_DIR=$(cd "$SCRIPT_DIR/.." >/dev/null && pwd -P)
source "$SCRIPT_DIR/lib/xcode.sh"
source "$SCRIPT_DIR/lib/deploy-lock.sh"
source "$SCRIPT_DIR/lib/build-cache.sh"
source "$SCRIPT_DIR/lib/signing.sh"
keypath_use_selected_xcode

# Only a Developer ID build may replace /Applications/KeyPath.app. macOS keeps one
# privacy row per bundle ID and binds it to the signature it first saw, so a
# build signed any other way (Apple Development, ad-hoc) claims the
# com.keypath.KeyPath row. Every later Developer ID build then reads as denied
# while its switch shows on, and re-adding it does not help (2026-11-08, the
# Air). Decide before anything is stopped or copied.
PREFERRED_SIGNING_IDENTITY="${CODESIGN_IDENTITY:-Developer ID Application: Micah Alpern (X2RKZ5TG99)}"
SIGNING_IDENTITY="$(kp_dev_signing_identity "$PREFERRED_SIGNING_IDENTITY")"
if [[ "$SIGNING_IDENTITY" != "$PREFERRED_SIGNING_IDENTITY" && "${KEYPATH_ALLOW_DEV_SIGNING:-0}" != "1" ]]; then
    echo "❌ $PREFERRED_SIGNING_IDENTITY is not in this Mac's keychain; nothing was changed." >&2
    echo "   A KeyPath signed any other way takes over KeyPath's Device Control and Data" >&2
    echo "   Access row, and Developer ID builds then stay denied." >&2
    echo "   Deploy from a Mac that has it (Scripts/air-iterate.sh builds on the mini)," >&2
    echo "   or set KEYPATH_ALLOW_DEV_SIGNING=1 if you accept that." >&2
    exit 1
fi
APP_NAME="KeyPath"
APP_BUNDLE="/Applications/${APP_NAME}.app"
MACOS_DIR="$APP_BUNDLE/Contents/MacOS"
RESOURCES_DIR="$APP_BUNDLE/Contents/Resources"
ENTITLEMENTS="$PROJECT_DIR/KeyPath.entitlements"
WAS_RUNNING=0
BUILD_SCOPE="${KEYPATH_QUICK_DEPLOY_BUILD_SCOPE:-app}"
if [[ "$BUILD_SCOPE" != "app" && "$BUILD_SCOPE" != "full" ]]; then
    echo "❌ KEYPATH_QUICK_DEPLOY_BUILD_SCOPE must be 'app' or 'full' (got '$BUILD_SCOPE')" >&2
    exit 1
fi
HOST_BRIDGE_MODE="${KEYPATH_QUICK_DEPLOY_HOST_BRIDGE:-0}"
# Full deploys always ship one matching set of Rust artifacts.
if [[ "$BUILD_SCOPE" == "full" ]]; then
    HOST_BRIDGE_MODE=1
    # All three build scripts copy artifacts from their own target directories.
    unset CARGO_TARGET_DIR
fi

# KeepAlive LaunchAgent that runs the headless KeyPath instance. We unload it for
# the copy+sign window so launchd can't respawn KeyPath onto a bundle whose
# signature is mid-rewrite — that race produces a crash report with
# SIGKILL (Code Signature Invalid) / Taskgated Invalid Signature.
AGENT_LABEL="com.keypath.agent"
AGENT_PLIST="$HOME/Library/LaunchAgents/${AGENT_LABEL}.plist"
AGENT_DOMAIN="gui/$(id -u)"
AGENT_WAS_LOADED=0

# Local module cache to avoid invalidations and sandboxed cache paths.
MODULE_CACHE="$PROJECT_DIR/.build/ModuleCache.noindex"
export CLANG_MODULECACHE_PATH="$MODULE_CACHE"
export SWIFT_MODULECACHE_PATH="$MODULE_CACHE"
MODULE_CACHE_FLAGS=(-Xcc "-fmodules-cache-path=$MODULE_CACHE")

# Build instrumentation
BUILD_STATS_FILE="$PROJECT_DIR/.build/build-stats.log"
BUILD_LOG_DIR="$PROJECT_DIR/.build/logs/quick-deploy"
BUILD_LOG_RETENTION_DAYS="${KEYPATH_QUICK_DEPLOY_LOG_RETENTION_DAYS:-7}"
LOCK_FILE="$PROJECT_DIR/.build/quick-deploy.lock"
BUILD_ID="$(date +%s%N | cut -c1-13)"  # Millisecond timestamp as build ID

cd "$PROJECT_DIR"

# Ensure .build directory exists for stats
mkdir -p "$PROJECT_DIR/.build" "$MODULE_CACHE" "$BUILD_LOG_DIR"

# --- Instrumentation Functions ---

log_build_event() {
    local event="$1"
    local duration="${2:-0}"
    local timestamp=$(date '+%Y-%m-%d %H:%M:%S')
    echo "$timestamp | $event | build_id=$BUILD_ID | duration_ms=$duration" >> "$BUILD_STATS_FILE"
}

get_time_ms() {
    perl -MTime::HiRes -e 'printf "%d\n", Time::HiRes::time()*1000' 2>/dev/null || echo "$(($(date +%s) * 1000))"
}

prune_old_build_logs() {
    local retention_days="$BUILD_LOG_RETENTION_DAYS"
    if [[ ! "$retention_days" =~ ^[0-9]+$ ]]; then
        retention_days=7
    fi
    find "$BUILD_LOG_DIR" -type f -name "build-*.log" -mtime +"$retention_days" -delete 2>/dev/null || true
}

write_build_log_header() {
    local log_file="$1"
    {
        echo "quick-deploy build diagnostics"
        echo "timestamp: $(date '+%Y-%m-%d %H:%M:%S')"
        echo "build_id: $BUILD_ID"
        echo "project_dir: $PROJECT_DIR"
        echo "branch: $(git branch --show-current 2>/dev/null || echo unknown)"
        echo "commit: $(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
        echo "DEVELOPER_DIR: ${DEVELOPER_DIR:-}"
        echo "build_scope: $BUILD_SCOPE"
        echo "host_bridge_mode: $HOST_BRIDGE_MODE"
        echo "CLANG_MODULECACHE_PATH: ${CLANG_MODULECACHE_PATH:-}"
        echo "SWIFT_MODULECACHE_PATH: ${SWIFT_MODULECACHE_PATH:-}"
        echo "module_cache_flags: ${MODULE_CACHE_FLAGS[*]}"
        echo "--- swift build output ---"
    } > "$log_file"
}

print_build_failure_diagnostics() {
    local log_file="$1"
    echo "❌ Build failed"
    echo "🧾 Full build log preserved at: $log_file"
    echo "   build_id=$BUILD_ID"
    echo "   CLANG_MODULECACHE_PATH=${CLANG_MODULECACHE_PATH:-}"
    echo "   SWIFT_MODULECACHE_PATH=${SWIFT_MODULECACHE_PATH:-}"
    echo "   module_cache_flags=${MODULE_CACHE_FLAGS[*]}"

    local first_match
    first_match=$(
        awk '
            /^--- swift build output ---$/ { in_output = 1; next }
            in_output && /error:|fatal error:|Stack dump|Please submit a bug report|swift-frontend/ { print NR; exit }
        ' "$log_file" || true
    )
    if [[ -n "$first_match" ]]; then
        local start=$((first_match - 12))
        local end=$((first_match + 40))
        if (( start < 1 )); then
            start=1
        fi
        echo "---- first relevant diagnostic (${start}-${end}) ----"
        sed -n "${start},${end}p" "$log_file" || true
    else
        echo "---- no compiler diagnostic marker found ----"
    fi

    echo "---- final 120 build log lines ----"
    tail -120 "$log_file" || true
}

# --- Lock Management ---

acquire_lock() {
    # The shared deploy lock serializes local PID checks and writes.
    # If lock exists and process is still running, skip this build
    if [[ -f "$LOCK_FILE" ]]; then
        local lock_pid=$(cat "$LOCK_FILE" 2>/dev/null || echo "")
        if [[ -n "$lock_pid" ]] && kill -0 "$lock_pid" 2>/dev/null; then
            # Another build is actually running
            echo "⏭️  Build already in progress (PID $lock_pid), skipping..."
            log_build_event "SKIPPED_CONCURRENT"
            return 1
        else
            # Stale lock file - remove it
            rm -f "$LOCK_FILE"
        fi
    fi

    # Create lock with our PID
    echo $$ > "$LOCK_FILE"
    return 0
}

release_lock() {
    if [[ -f "$LOCK_FILE" && "$(cat "$LOCK_FILE" 2>/dev/null)" == "$$" ]]; then
        rm -f "$LOCK_FILE"
    fi
}

# Re-load the KeepAlive agent we unloaded for the signing window. Idempotent:
# only bootstraps when we actually unloaded it and it isn't already loaded.
# RunAtLoad=true makes launchd relaunch the headless KeyPath instance.
reload_agent() {
    if [[ "$AGENT_WAS_LOADED" == "1" ]] && [[ -f "$AGENT_PLIST" ]]; then
        if ! launchctl print "${AGENT_DOMAIN}/${AGENT_LABEL}" >/dev/null 2>&1; then
            echo "▶️  Reloading ${AGENT_LABEL}..."
            launchctl bootstrap "${AGENT_DOMAIN}" "$AGENT_PLIST" 2>/dev/null || true
        fi
    fi
}

cleanup() {
    local exit_code=$?
    # Always restore the agent, even on failure, so KeyPath is never left disabled.
    reload_agent
    release_lock
    keypath_release_deploy_lock

    if [[ $exit_code -ne 0 ]] && [[ $exit_code -ne 130 ]]; then
        # Non-zero exit that isn't SIGINT
        log_build_event "FAILED" "0"
    fi
}

# --- Main Build Logic ---

if ! keypath_acquire_deploy_lock "quick-deploy ($PROJECT_DIR)" "${KEYPATH_QUICK_DEPLOY_LOCK_TIMEOUT_SECONDS:-600}"; then
    log_build_event "SKIPPED_DEPLOY_LOCK"
    exit 75  # Nothing was installed, so never report success.
fi

trap cleanup EXIT
if ! acquire_lock; then
    exit 75  # Nothing was installed, so never report success.
fi

BUILD_START_MS=$(get_time_ms)
log_build_event "STARTED"

# Check prerequisites
if [[ ! -d "$APP_BUNDLE" ]]; then
    echo "❌ App bundle not found at $APP_BUNDLE"
    echo "💡 Run './build.sh' once to create the initial app structure"
    log_build_event "FAILED_NO_BUNDLE"
    exit 1
fi

# Without pandoc we can reuse only an exact-version baseline. Check before stopping the app.
if ! command -v pandoc >/dev/null 2>&1; then
    help_version=$(plutil -extract appVersion raw -o - "$RESOURCES_DIR/OfflineHelp/manifest.json" 2>/dev/null || true)
    app_version=$(plutil -extract CFBundleShortVersionString raw -o - "$PROJECT_DIR/Sources/KeyPathApp/Info.plist")
    if [[ -z "$help_version" || "$help_version" != "$app_version" ]]; then
        echo "Offline Help for $app_version needs pandoc. Install it with brew install pandoc before deploying." >&2
        exit 1
    fi
fi

# Check if SwiftPM is already building (additional safety)
SWIFTPM_LOCK="$PROJECT_DIR/.build/workspace-state.json"
if [[ -f "$SWIFTPM_LOCK" ]] && lsof "$SWIFTPM_LOCK" 2>/dev/null | grep -q swift; then
    echo "⏭️  SwiftPM build in progress, skipping..."
    log_build_event "SKIPPED_SWIFTPM_BUSY"
    exit 0
fi

keypath_prepare_build_cache "$PROJECT_DIR" "$PROJECT_DIR/.build"
mkdir -p "$MODULE_CACHE" "$BUILD_LOG_DIR"
prune_old_build_logs

# Build debug (incremental). The default app scope keeps UI loops away from
# companion products that are irrelevant for visual iteration.
if [[ "$BUILD_SCOPE" == "app" ]]; then
    echo "🔨 Building KeyPath app product..."
    PRODUCT_FLAGS=(--product KeyPath)
else
    echo "🔨 Building full package..."
    PRODUCT_FLAGS=()
fi
BUILD_LOG="$BUILD_LOG_DIR/build-${BUILD_ID}.log"
write_build_log_header "$BUILD_LOG"
# Optional build-system override. Unset, or the legacy value "native", means use
# the toolchain default; SwiftPM now warns when passed --build-system native.
BUILD_SYSTEM_FLAGS=()
if [[ -n "${KEYPATH_BUILD_SYSTEM:-}" && "${KEYPATH_BUILD_SYSTEM:-}" != "native" ]]; then
    BUILD_SYSTEM_FLAGS=(--build-system "$KEYPATH_BUILD_SYSTEM")
fi
# ${arr[@]+...} guard: bash 3.2 under `set -u` treats expanding an empty array as unbound
if ! swift build --disable-automatic-resolution ${BUILD_SYSTEM_FLAGS[@]+"${BUILD_SYSTEM_FLAGS[@]}"} "${MODULE_CACHE_FLAGS[@]}" ${PRODUCT_FLAGS[@]+"${PRODUCT_FLAGS[@]}"} >> "$BUILD_LOG" 2>&1; then
    BUILD_END_MS=$(get_time_ms)
    DURATION=$((BUILD_END_MS - BUILD_START_MS))
    print_build_failure_diagnostics "$BUILD_LOG"
    log_build_event "BUILD_FAILED" "$DURATION"
    exit 1
fi

if ! BIN_DIR_OUTPUT=$(swift build --show-bin-path --disable-automatic-resolution ${BUILD_SYSTEM_FLAGS[@]+"${BUILD_SYSTEM_FLAGS[@]}"} "${MODULE_CACHE_FLAGS[@]}" 2>> "$BUILD_LOG"); then
    BUILD_END_MS=$(get_time_ms)
    DURATION=$((BUILD_END_MS - BUILD_START_MS))
    print_build_failure_diagnostics "$BUILD_LOG"
    log_build_event "SHOW_BIN_PATH_FAILED" "$DURATION"
    exit 1
fi
BIN_DIR=$(printf '%s\n' "$BIN_DIR_OUTPUT" | tail -1)
if [[ -z "$BIN_DIR" ]]; then
    BUILD_END_MS=$(get_time_ms)
    DURATION=$((BUILD_END_MS - BUILD_START_MS))
    echo "swift build --show-bin-path produced no output" >> "$BUILD_LOG"
    print_build_failure_diagnostics "$BUILD_LOG"
    log_build_event "SHOW_BIN_PATH_EMPTY" "$DURATION"
    exit 1
fi
tail -3 "$BUILD_LOG" || true
rm -f "$BUILD_LOG"

# Get the built binary
DEBUG_BIN="$BIN_DIR/KeyPath"
CLI_BIN="$BIN_DIR/keypath-cli"

if [[ ! -f "$DEBUG_BIN" ]]; then
    echo "❌ Build failed - binary not found"
    log_build_event "FAILED_NO_BINARY"
    exit 1
fi
if [[ "$BUILD_SCOPE" == "full" ]]; then
    if [[ ! -f "$CLI_BIN" ]]; then
        echo "❌ Build failed - CLI binary not found"
        log_build_event "FAILED_NO_CLI_BINARY"
        exit 1
    fi
else
    echo "ℹ️  Keeping the installed keypath-cli; set KEYPATH_QUICK_DEPLOY_BUILD_SCOPE=full to refresh it."
fi

# Rebuild the Rust host bridge only for full deploys or explicit opt-in. UI-only
# changes do not need to pay this cost on every cycle.
if [[ "$HOST_BRIDGE_MODE" == "1" ]]; then
    ./Scripts/build-kanata-host-bridge.sh >/dev/null
else
    echo "ℹ️  Skipping host bridge rebuild; set KEYPATH_QUICK_DEPLOY_HOST_BRIDGE=1 to refresh it."
fi

KANATA_HOST_BRIDGE_SRC="$PROJECT_DIR/build/kanata-host-bridge/libkeypath_kanata_host_bridge.dylib"
if [[ "$HOST_BRIDGE_MODE" == "1" && ! -f "$KANATA_HOST_BRIDGE_SRC" ]]; then
    echo "❌ Build failed - host bridge not found"
    log_build_event "FAILED_NO_HOST_BRIDGE"
    exit 1
fi

KANATA_UNIVERSAL="$PROJECT_DIR/build/kanata-universal"
SIMULATOR_SRC="$PROJECT_DIR/build/kanata-simulator"
SIMULATOR_DST="$APP_BUNDLE/Contents/Library/KeyPath/kanata-simulator"
if [[ "$BUILD_SCOPE" == "full" ]]; then
    # Use the normal source caches. Sign the packaged copies below.
    SKIP_CODESIGN=1 ./Scripts/build-kanata.sh
    SKIP_CODESIGN=1 ./Scripts/build-kanata-simulator.sh
    for artifact in "$KANATA_UNIVERSAL" "$SIMULATOR_SRC"; do
        if [[ ! -x "$artifact" || ! -f "$artifact" || ! -s "$artifact" ]]; then
            echo "Missing or invalid build output: $artifact" >&2
            log_build_event "FAILED_KANATA_ARTIFACT"
            exit 1
        fi
    done
fi

# Finding a certificate does not prove this session can use its private key.
# Sign a disposable copy before unloading the agent or touching the live app.
probe_signing() (
    local probe
    probe=$(mktemp "$PROJECT_DIR/.build/signing-probe.XXXXXX") || return 1
    trap 'rm -f "$probe"' EXIT
    cp "$DEBUG_BIN" "$probe" || return 1
    codesign --force --options=runtime --timestamp=none --sign "${SIGNING_IDENTITY:--}" "$probe"
)
if ! probe_signing; then
    echo "❌ Could not sign the build. KeyPath was left untouched. Retry from the logged-in Mac session." >&2
    log_build_event "FAILED_SIGNING_PROBE"
    exit 1
fi

# Unload the KeepAlive LaunchAgent first. Without this, the kill below is
# futile: launchd respawns KeyPath within ThrottleInterval, and the respawned
# process is alive during the in-place re-sign — producing a crash report with
# SIGKILL (Code Signature Invalid) / Taskgated Invalid Signature. The agent is
# restored in cleanup() (runs on every exit path), so a failed deploy never leaves
# KeyPath disabled.
if launchctl print "${AGENT_DOMAIN}/${AGENT_LABEL}" >/dev/null 2>&1; then
    AGENT_WAS_LOADED=1
    echo "⏸️  Unloading ${AGENT_LABEL} so launchd won't respawn KeyPath during signing..."
    launchctl bootout "${AGENT_DOMAIN}/${AGENT_LABEL}" 2>/dev/null || true
    for _ in {1..40}; do
        launchctl print "${AGENT_DOMAIN}/${AGENT_LABEL}" >/dev/null 2>&1 || break
        sleep 0.05
    done
fi

# Stop the currently running app before mutating the bundle on disk.
#
# Replacing binaries and re-signing a live .app can invalidate pages that the old
# process still has mapped, which shows up as a crash report with:
#   SIGKILL (Code Signature Invalid)
#   namespace CODESIGNING / Invalid Page
if pgrep -x "$APP_NAME" > /dev/null; then
    WAS_RUNNING=1
    echo "🛑 Stopping running $APP_NAME before deploy..."
    pkill -x "$APP_NAME" 2>/dev/null || true
    # Wait up to 6s for graceful shutdown
    for _ in {1..120}; do
        if ! pgrep -x "$APP_NAME" >/dev/null; then
            break
        fi
        sleep 0.05
    done
    # Force-kill if still alive — proceeding with the process running causes
    # SIGKILL (Code Signature Invalid) when the replaced binary invalidates
    # mapped pages in the old process.
    if pgrep -x "$APP_NAME" >/dev/null; then
        echo "⚠️  $APP_NAME did not exit in time, sending SIGKILL..."
        pkill -9 -x "$APP_NAME" 2>/dev/null || true
        sleep 0.2
    fi
fi

# Copy binary to app bundle
echo "📦 Deploying..."
cp "$DEBUG_BIN" "$MACOS_DIR/$APP_NAME"
if [[ "$BUILD_SCOPE" == "full" && -f "$CLI_BIN" ]]; then
    cp "$CLI_BIN" "$MACOS_DIR/keypath-cli"
fi

# Remove retired privileged-stack payload left in an older deployed bundle
# (ADR-047): the session runtime ships no helper, launcher, or LaunchDaemon plist.
rm -rf "$APP_BUNDLE/Contents/Library/HelperTools" "$APP_BUNDLE/Contents/Library/LaunchDaemons"
rm -f "$APP_BUNDLE/Contents/Library/KeyPath/kanata-launcher"
# Insights is linked into the app now; drop a bundle an older deploy left.
rm -rf "$APP_BUNDLE/Contents/PlugIns/Insights.bundle"
rmdir "$APP_BUNDLE/Contents/PlugIns" 2>/dev/null || true

# Ensure "Kanata Engine.app" bundle structure exists around the kanata binary.
# The full build creates this; quick-deploy just ensures it's present.
KANATA_ENGINE_APP="$APP_BUNDLE/Contents/Library/KeyPath/Kanata Engine.app"
KANATA_ENGINE_CONTENTS="$KANATA_ENGINE_APP/Contents"
KANATA_ENGINE_MACOS="$KANATA_ENGINE_CONTENTS/MacOS"
mkdir -p "$KANATA_ENGINE_MACOS"

# Install full-scope companions even when an older copy already exists.
if [[ "$BUILD_SCOPE" == "full" ]]; then
    install -m 755 "$KANATA_UNIVERSAL" "$KANATA_ENGINE_MACOS/kanata"
    install -m 755 "$SIMULATOR_SRC" "$SIMULATOR_DST"
elif [[ ! -f "$KANATA_ENGINE_MACOS/kanata" && -f "$KANATA_UNIVERSAL" ]]; then
    install -m 755 "$KANATA_UNIVERSAL" "$KANATA_ENGINE_MACOS/kanata"
fi

# Remove legacy symlink if present
OLD_KANATA="$APP_BUNDLE/Contents/Library/KeyPath/kanata"
rm -f "$OLD_KANATA"

if [[ ! -f "$KANATA_ENGINE_MACOS/kanata" ]]; then
    echo "❌ Kanata Engine.app has no kanata binary. Run ./Scripts/build-kanata.sh first."
    log_build_event "FAILED_NO_KANATA_BINARY"
    exit 1
fi

# Copy committed Info.plist
cp "$PROJECT_DIR/Sources/KeyPathApp/Resources/KanataEngine-Info.plist" "$KANATA_ENGINE_CONTENTS/Info.plist"

# Copy icon into "Kanata Engine.app"/Contents/Resources/
KANATA_ENGINE_RESOURCES="$KANATA_ENGINE_CONTENTS/Resources"
mkdir -p "$KANATA_ENGINE_RESOURCES"
KANATA_ICON_SRC="$PROJECT_DIR/Sources/KeyPathApp/Resources/KanataEngineIcon.icns"
if [[ -f "$KANATA_ICON_SRC" ]]; then
    cp "$KANATA_ICON_SRC" "$KANATA_ENGINE_RESOURCES/KanataEngineIcon.icns"
fi

# Inject the main app's version into "Kanata Engine.app" so the bundle version
# stays in sync across releases (the source plist uses placeholder values).
_MAIN_VER=$(defaults read "$PROJECT_DIR/Sources/KeyPathApp/Info" CFBundleShortVersionString 2>/dev/null || echo "1.0")
_MAIN_BUILD=$(defaults read "$PROJECT_DIR/Sources/KeyPathApp/Info" CFBundleVersion 2>/dev/null || echo "1")
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $_MAIN_VER" "$KANATA_ENGINE_CONTENTS/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $_MAIN_BUILD" "$KANATA_ENGINE_CONTENTS/Info.plist"

KANATA_HOST_BRIDGE_DST="$APP_BUNDLE/Contents/Library/KeyPath/libkeypath_kanata_host_bridge.dylib"
if [[ "$HOST_BRIDGE_MODE" == "1" ]]; then
    mkdir -p "$(dirname "$KANATA_HOST_BRIDGE_DST")"
    cp "$KANATA_HOST_BRIDGE_SRC" "$KANATA_HOST_BRIDGE_DST"
fi

# Sync app resources for fast iteration (quick-deploy doesn't rebuild the bundle).
# This ensures new images/scripts added under Sources/KeyPathApp/Resources show up
# immediately without requiring a full ./build.sh.
mkdir -p "$RESOURCES_DIR"
# Offline help needs pandoc. A UI deploy without it keeps the installed help
# rather than aborting; a fresh build replaces the folder so no stale article stays.
if command -v pandoc >/dev/null 2>&1; then
    rm -rf "$RESOURCES_DIR/OfflineHelp"
    python3 "$PROJECT_DIR/Scripts/build-offline-help.py" --output "$RESOURCES_DIR/OfflineHelp"
else
    echo "⚠️  pandoc not found; keeping the installed offline help (brew install pandoc to rebuild it)"
fi
if command -v rsync >/dev/null 2>&1; then
    rsync -a "$PROJECT_DIR/Sources/KeyPathApp/Resources/" "$RESOURCES_DIR/"
else
    cp -R "$PROJECT_DIR/Sources/KeyPathApp/Resources/." "$RESOURCES_DIR/"
fi

# Plain Text("…")/Button("…") in every module look up the main bundle.
"$PROJECT_DIR/Scripts/l10n/compile-strings.sh" "$RESOURCES_DIR"

# The app's Info.plist (declared languages, usage strings) changes too; the
# release build copies it, so a quick deploy must as well.
cp "$PROJECT_DIR/Sources/KeyPathApp/Info.plist" "$APP_BUNDLE/Contents/Info.plist"

# Sync SwiftPM resource bundles (e.g. KeyPath_KeyPathAppKit.bundle) so that
# newly added images, markdown docs, etc. appear without a full ./build.sh.
for bundle in "$BIN_DIR"/KeyPath_*.bundle; do
    [[ -d "$bundle" ]] || continue
    rsync -a "$bundle" "$RESOURCES_DIR/"
done

# Add the missing rpath for Sparkle framework (debug builds don't have this)
if ! otool -l "$MACOS_DIR/$APP_NAME" | grep -q "@executable_path/../Frameworks"; then
    install_name_tool -add_rpath "@executable_path/../Frameworks" "$MACOS_DIR/$APP_NAME" 2>/dev/null || true
fi
if [[ -f "$MACOS_DIR/keypath-cli" ]] && ! otool -l "$MACOS_DIR/keypath-cli" | grep -q "@executable_path/../Frameworks"; then
    install_name_tool -add_rpath "@executable_path/../Frameworks" "$MACOS_DIR/keypath-cli" 2>/dev/null || true
fi
if [[ ! -f "$APP_BUNDLE/Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle" ]]; then
    echo "❌ Sparkle.framework is missing from the deployed app bundle" >&2
    exit 1
fi
RPATH_EXECUTABLES=("$MACOS_DIR/$APP_NAME")
if [[ -f "$MACOS_DIR/keypath-cli" ]]; then
    RPATH_EXECUTABLES+=("$MACOS_DIR/keypath-cli")
fi
for executable in "${RPATH_EXECUTABLES[@]}"; do
    if ! otool -l "$executable" | grep -q "@executable_path/../Frameworks"; then
        echo "❌ $(basename "$executable") is missing @executable_path/../Frameworks rpath" >&2
        echo "   Without this, dyld cannot load the embedded Sparkle.framework at launch." >&2
        exit 1
    fi
done

# Re-sign with entitlements (prefer Developer ID, then Apple Development, which
# keeps permission grants across deploys on a machine without Developer ID).
# NOTE: "Kanata Engine.app" and inner binaries are signed here WITHOUT entitlements
# (just --options=runtime). This produces a dev-only ad-hoc-equivalent signature
# sufficient for local testing, but NOT equivalent to the distribution signature
# from build-and-sign.sh which applies proper entitlements and a notarizable
# Developer ID identity to every artifact.
# BuildInfo.plist is written only by build-and-sign.sh, so an incremental
# deploy left it naming whichever full build last ran. Stamp this deploy's
# commit and time before signing seals the bundle.
BUILD_INFO="$APP_BUNDLE/Contents/Resources/BuildInfo.plist"
if [ -f "$BUILD_INFO" ]; then
    /usr/libexec/PlistBuddy -c "Set :GitCommit $(git -C "$PROJECT_DIR" rev-parse --short=9 HEAD)" "$BUILD_INFO" 2>/dev/null \
        || /usr/libexec/PlistBuddy -c "Add :GitCommit string $(git -C "$PROJECT_DIR" rev-parse --short=9 HEAD)" "$BUILD_INFO"
    /usr/libexec/PlistBuddy -c "Set :BuildDate $(date -u +%Y-%m-%dT%H:%M:%SZ)" "$BUILD_INFO" 2>/dev/null || true
    # The version too: after a release bumps Info.plist, About and
    # `keypath-cli status` went on naming the previous version.
    for key in CFBundleShortVersionString CFBundleVersion; do
        /usr/libexec/PlistBuddy -c "Set :$key $(plutil -extract "$key" raw -o - "$PROJECT_DIR/Sources/KeyPathApp/Info.plist")" "$BUILD_INFO" 2>/dev/null || true
    done
fi

echo "✍️  Signing..."
# PREFERRED_SIGNING_IDENTITY and SIGNING_IDENTITY were chosen, and a non-Developer
# ID identity refused, at the top of this script.
CLI_EXEC="$APP_BUNDLE/Contents/MacOS/keypath-cli"
LOCAL_CODESIGN_FLAGS=(--timestamp=none)

# Re-sign nested executables that need a stable signing identifier and re-seal the
# app afterwards. `codesign --deep` on the app re-signs nested executables with a
# filename-derived identifier ("keypath-cli"), so after the --deep pass we re-sign
# them with the correct identifiers, then re-seal the OUTER app WITHOUT --deep so
# the corrected nested signatures are preserved. $1 = signing identity ("-" for ad-hoc).
resign_nested_identifiers() {
    local sign_id="$1"
    # Ad-hoc test binaries have no team identity for hardened library validation.
    local runtime_flags=(--options=0)
    if [[ "$sign_id" != "-" ]]; then runtime_flags=(--options=runtime); fi
    if [[ -f "$CLI_EXEC" ]]; then
        codesign --force "${runtime_flags[@]}" "${LOCAL_CODESIGN_FLAGS[@]}" \
            --identifier "com.keypath.KeyPath.CLI" \
            --sign "$sign_id" \
            "$CLI_EXEC" || echo "⚠️  Failed to re-sign keypath-cli with com.keypath.KeyPath.CLI identifier"
    fi
    if [[ "$BUILD_SCOPE" == "full" ]]; then
        codesign --force "${runtime_flags[@]}" "${LOCAL_CODESIGN_FLAGS[@]}" --sign "$sign_id" "$KANATA_ENGINE_APP"
        codesign --force "${runtime_flags[@]}" "${LOCAL_CODESIGN_FLAGS[@]}" --sign "$sign_id" \
            --identifier com.keypath.kanata-simulator "$SIMULATOR_DST"
        codesign --force "${runtime_flags[@]}" "${LOCAL_CODESIGN_FLAGS[@]}" --sign "$sign_id" \
            --identifier com.keypath.kanata-host-bridge "$KANATA_HOST_BRIDGE_DST"
    fi
    codesign --force "${runtime_flags[@]}" "${LOCAL_CODESIGN_FLAGS[@]}" --sign "$sign_id" --entitlements "$ENTITLEMENTS" "$APP_BUNDLE"
}

if [[ -n "$SIGNING_IDENTITY" ]]; then
    if [[ "$SIGNING_IDENTITY" != "$PREFERRED_SIGNING_IDENTITY" ]]; then
        echo "ℹ️  $PREFERRED_SIGNING_IDENTITY not found; signing with Apple Development ($SIGNING_IDENTITY)."
        echo "   Permissions persist across deploys."
    fi
    if [[ -d "$APP_BUNDLE/Contents/Library/KeyPath/Kanata Engine.app" ]]; then
        codesign --force --options=runtime "${LOCAL_CODESIGN_FLAGS[@]}" --sign "$SIGNING_IDENTITY" "$APP_BUNDLE/Contents/Library/KeyPath/Kanata Engine.app/Contents/MacOS/kanata" || echo "⚠️  Failed to sign Kanata Engine kanata binary"
        codesign --force --options=runtime "${LOCAL_CODESIGN_FLAGS[@]}" --sign "$SIGNING_IDENTITY" "$APP_BUNDLE/Contents/Library/KeyPath/Kanata Engine.app" || echo "⚠️  Failed to sign Kanata Engine.app bundle"
    fi
    if [[ -f "$APP_BUNDLE/Contents/Library/KeyPath/libkeypath_kanata_host_bridge.dylib" ]]; then
        codesign --force --options=runtime "${LOCAL_CODESIGN_FLAGS[@]}" --sign "$SIGNING_IDENTITY" "$APP_BUNDLE/Contents/Library/KeyPath/libkeypath_kanata_host_bridge.dylib" 2>/dev/null || true
    fi
    if [[ -f "$APP_BUNDLE/Contents/MacOS/keypath-cli" ]]; then
        codesign --force --options=runtime "${LOCAL_CODESIGN_FLAGS[@]}" --identifier "com.keypath.KeyPath.CLI" --sign "$SIGNING_IDENTITY" "$APP_BUNDLE/Contents/MacOS/keypath-cli" 2>/dev/null || true
    fi
    codesign --force --options=runtime "${LOCAL_CODESIGN_FLAGS[@]}" --sign "$SIGNING_IDENTITY" --entitlements "$ENTITLEMENTS" --deep "$APP_BUNDLE"
    resign_nested_identifiers "$SIGNING_IDENTITY"
else
    echo "⚠️  No Developer ID or Apple Development identity found; using ad-hoc signing."
    echo "   macOS will drop Device Control and Data Access on every deploy."
    codesign --force "${LOCAL_CODESIGN_FLAGS[@]}" --sign - --entitlements "$ENTITLEMENTS" --deep "$APP_BUNDLE"
    resign_nested_identifiers "-"
fi

# Verify signature is valid before restarting — catch any silent corruption.
if ! codesign --verify --strict "$APP_BUNDLE" 2>/dev/null; then
    echo "❌ Code signature verification failed after signing!"
    echo "   The app may crash with 'Code Signature Invalid' if launched."
    echo "   Try a full build: ./build.sh"
    log_build_event "SIGN_VERIFY_FAILED"
    exit 1
fi

if [[ "$BUILD_SCOPE" == "full" ]]; then
    for artifact in "$KANATA_ENGINE_APP" "$SIMULATOR_DST" "$KANATA_HOST_BRIDGE_DST" "$CLI_EXEC"; do
        codesign --verify --strict "$artifact"
    done
    if [[ "$SIGNING_IDENTITY" == "Developer ID Application:"* ]]; then
        "$SCRIPT_DIR/verify-identity-contract.sh" --app "$APP_BUNDLE"
    fi
fi

# Restart the app only if it was running when deploy began.
if [[ "$WAS_RUNNING" == "1" ]]; then
    echo "🔄 Restarting..."
    open "$APP_BUNDLE"
else
    echo "ℹ️  Deploy complete; app was not running, so it was not relaunched."
fi

BUILD_END_MS=$(get_time_ms)
DURATION=$((BUILD_END_MS - BUILD_START_MS))

# Try what was just installed. The quick app-only loop skips this.
if [[ "$WAS_RUNNING" == "1" && "$BUILD_SCOPE" == "full" ]]; then
    echo "🔎 Trying the installed app..."
    CHECK_STATUS=0
    "$SCRIPT_DIR/qa-installed-app.py" || CHECK_STATUS=$?
    # 75: someone is using this Mac, so nothing was tried.
    if [[ "$CHECK_STATUS" != "0" && "$CHECK_STATUS" != "75" ]]; then
        echo "❌ KeyPath was installed, but the installed app failed its check." >&2
        log_build_event "INSTALLED_CHECK_FAILED" "$DURATION"
        exit "$CHECK_STATUS"
    fi
    [[ "$CHECK_STATUS" == "0" ]] || CHECK_NOTE=" Installed-app check SKIPPED."
elif [[ "$BUILD_SCOPE" == "full" ]]; then
    CHECK_NOTE=" Installed-app check SKIPPED: KeyPath was not running. Start it, then run Scripts/qa-installed-app.py."
fi

echo "✅ Done! (${DURATION}ms)${CHECK_NOTE:-}"
log_build_event "SUCCESS" "$DURATION"
