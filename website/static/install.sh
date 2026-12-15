#!/usr/bin/env sh
set -eu

REPO="Kokoserver/korent"
VERSION="${KORENT_VERSION:-latest}"
INSTALL_DIR="${KORENT_INSTALL_DIR:-$HOME/.local/bin}"

OS="$(uname -s)"
ARCH="$(uname -m)"

case "$OS" in
    Linux)
        case "$ARCH" in
            x86_64|amd64) ASSET="korent-x86_64-linux-musl" ;;
            *)
                echo "Unsupported Linux architecture: $ARCH" >&2
                echo "Build from source with: git clone https://github.com/$REPO && cd korent && zig build cli" >&2
                exit 1
                ;;
        esac
        ;;
    Darwin)
        case "$ARCH" in
            arm64|aarch64) ASSET="korent-aarch64-macos" ;;
            *)
                echo "Unsupported macOS architecture: $ARCH" >&2
                echo "Build from source with: git clone https://github.com/$REPO && cd korent && zig build cli" >&2
                exit 1
                ;;
        esac
        ;;
    *)
        echo "Unsupported OS: $OS (use install.ps1 on Windows)" >&2
        exit 1
        ;;
esac

if [ "$VERSION" = "latest" ]; then
    URL="https://github.com/$REPO/releases/latest/download/$ASSET"
else
    URL="https://github.com/$REPO/releases/download/$VERSION/$ASSET"
fi

mkdir -p "$INSTALL_DIR"
TMP_FILE="$(mktemp "${INSTALL_DIR}/korent.XXXXXX")"
trap 'rm -f "$TMP_FILE"' EXIT INT TERM

echo "Downloading korent ($VERSION) from $URL..."
if command -v curl >/dev/null 2>&1; then
    curl -fsSL "$URL" -o "$TMP_FILE"
elif command -v wget >/dev/null 2>&1; then
    wget -qO "$TMP_FILE" "$URL"
else
    echo "Error: curl or wget is required to download korent." >&2
    exit 1
fi

chmod +x "$TMP_FILE"
mv "$TMP_FILE" "$INSTALL_DIR/korent"
trap - EXIT INT TERM

echo "Installed korent to $INSTALL_DIR/korent"
"$INSTALL_DIR/korent" version || true

case ":$PATH:" in
    *":$INSTALL_DIR:"*) ;;
    *)
        echo ""
        echo "Add $INSTALL_DIR to your PATH to run 'korent' anywhere:"
        echo "  export PATH=\"$INSTALL_DIR:\$PATH\""
        ;;
esac

echo ""
echo "Get started:"
echo "  korent new my-api"
