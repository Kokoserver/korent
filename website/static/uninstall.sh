#!/usr/bin/env sh
set -eu

INSTALL_DIR="${KORENT_INSTALL_DIR:-$HOME/.local/bin}"
BIN_PATH="$INSTALL_DIR/korent"

if [ -f "$BIN_PATH" ]; then
    rm -f "$BIN_PATH"
    echo "Removed $BIN_PATH"
else
    echo "korent was not found at $BIN_PATH"
fi

echo "Uninstalled korent CLI."
