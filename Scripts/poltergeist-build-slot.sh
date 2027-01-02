#!/bin/sh
set -eu

if command -v build-slot >/dev/null 2>&1; then
    exec build-slot -- "$@"
fi

exec "$@"
