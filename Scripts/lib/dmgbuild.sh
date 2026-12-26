#!/bin/bash
# Runs the pinned dmgbuild, which draws the installer window. uv fetches and caches
# it, so nothing is installed. DMGBUILD_BIN overrides it with a local copy.
KP_DMGBUILD_VERSION=2.0.0

kp_dmgbuild() {
    if [ -n "${DMGBUILD_BIN:-}" ]; then
        "$DMGBUILD_BIN" "$@"
    else
        uvx --quiet --from "dmgbuild==$KP_DMGBUILD_VERSION" \
            --with ds_store==1.3.4 --with mac_alias==2.2.4 dmgbuild "$@"
    fi
}
