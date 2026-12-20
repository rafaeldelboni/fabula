#!/bin/sh
# Engine checkout bootstrap: installs the pinned emsdk into the
# repo's tools/ (scripts/web/compile-examples resolves it there).
# Zig comes from PATH (0.17.x).
#
# The emsdk pin lives in scripts/install-tools — the single source;
# keep toolchain bumps in one place.
# Skips what exists; re-run safe.
set -e
export FABULA_TOOLS_DIR="$PWD/tools"
exec bash "$(cd "$(dirname "$0")/../scripts" && pwd)/install-tools"
