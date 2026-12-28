#!/bin/sh
# Downloads the latest release and installs it into /Applications.
#   curl -fsSL https://raw.githubusercontent.com/MohammadZaheen04/realme-t310/main/install.sh | sh
set -eu

APP="Realme TWS Mac Controller.app"
URL="https://github.com/MohammadZaheen04/realme-t310/releases/latest/download/Realme-TWS-Mac-Controller.zip"
INSTALL_DIR=${BUDSBAR_INSTALL_DIR:-/Applications}
DEST="$INSTALL_DIR/$APP"
TMP=$(mktemp -d)
STAGE=""
INSTALLED=0
COMPLETED=0

cleanup() {
    result=$?
    trap - EXIT HUP INT TERM
    if [ "$COMPLETED" -eq 0 ] && [ -n "$STAGE" ]; then
        if [ "$INSTALLED" -eq 1 ]; then rm -rf "$DEST"; fi
        if [ -e "$STAGE/previous.app" ] || [ -L "$STAGE/previous.app" ]; then
            if ! mv "$STAGE/previous.app" "$DEST"; then
                echo "Could not restore the previous app. It is preserved at $STAGE/previous.app" >&2
                rm -rf "$TMP"
                exit 1
            fi
        fi
    fi
    if [ -n "$STAGE" ]; then rm -rf "$STAGE"; fi
    rm -rf "$TMP"
    exit "$result"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

echo "Downloading ${APP}..."
curl -fsSL "$URL" -o "$TMP/app.zip"
ditto -x -k "$TMP/app.zip" "$TMP/out"
SOURCE="$TMP/out/$APP"
# Validate the expected layout and signature before touching an existing installation.
test -d "$SOURCE"
test ! -L "$SOURCE"
test -f "$SOURCE/Contents/Info.plist"
test -x "$SOURCE/Contents/MacOS/BudsBar"
plutil -lint "$SOURCE/Contents/Info.plist" >/dev/null
test "$(plutil -extract CFBundleExecutable raw -o - "$SOURCE/Contents/Info.plist")" = BudsBar
codesign --verify --deep --strict "$SOURCE"
# The build is ad-hoc signed, so Gatekeeper would otherwise refuse a downloaded copy.
xattr -dr com.apple.quarantine "$SOURCE"

# Stage on the destination filesystem so replacement and rollback use local renames.
STAGE=$(mktemp -d "$INSTALL_DIR/.budsbar-install.XXXXXX")
mv "$SOURCE" "$STAGE/replacement.app"
if [ -e "$DEST" ] || [ -L "$DEST" ]; then mv "$DEST" "$STAGE/previous.app"; fi
mv "$STAGE/replacement.app" "$DEST"
INSTALLED=1
open "$DEST"
COMPLETED=1
echo "Installed to $INSTALL_DIR and launched."
