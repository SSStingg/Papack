#!/bin/zsh
set -e
cd "$(dirname "$0")"
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
# Xcode may be a symlink to external disk; fall back to xcode-select path
if [ ! -d "$DEVELOPER_DIR" ]; then unset DEVELOPER_DIR; fi
swift build -c release
BIN=.build/release/Papack
APP=/Applications/Papack.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Papack"
cp Info.plist "$APP/Contents/Info.plist"
[ -f AppIcon.icns ] && cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
mkdir -p "$APP/Contents/Resources/l10n"
cp Resources/l10n/*.json "$APP/Contents/Resources/l10n/"
# Strip local symbols from the installed binary only (source tree
# untouched): 8.2MB -> ~3MB. Must run before codesign below so the
# signature covers the stripped binary; designated requirement stays
# identifier + certificate leaf, FDA grant unaffected.
strip -x "$APP/Contents/MacOS/Papack"
# Stable local signing identity: ad-hoc signing binds TCC grants
# (Full Disk Access) to the cdhash, which changes every rebuild and
# silently voids the user's authorization (verified 2026-12-19:
# TCC csreq pinned old cdhash, remove/re-add did not refresh it).
# Signing with the persistent self-signed identity in the dedicated
# keychain gives designated requirement identifier + certificate
# leaf, stable across rebuilds, so FDA granted once stays granted.
# The keychain + password live in Application Support/Papack/signing
# (created once, reused; recreating it would void TCC grants again).
SIGN_DIR="$HOME/Library/Application Support/Papack/signing"
SIGN_KC="$SIGN_DIR/papack-signing.keychain-db"
if [ -f "$SIGN_KC" ] && [ -f "$SIGN_DIR/keychain-pass" ]; then
  # Password via stdin (security -i), never argv: -p would expose
  # it in `ps` to every local process. A password with whitespace
  # or quotes cannot ride the interactive parser safely, so fall
  # back to the interactive prompt (still no argv).
  IFS= read -r SIGN_PASS < "$SIGN_DIR/keychain-pass" || SIGN_PASS=""
  case "$SIGN_PASS" in
    ''|*[[:space:]\"\'\\]*)
      security unlock-keychain "$SIGN_KC" ;;
    *)
      printf 'unlock-keychain -p %s "%s"\n' "$SIGN_PASS" "$SIGN_KC" | security -i >/dev/null ;;
  esac
  unset SIGN_PASS
  codesign --force --deep --keychain "$SIGN_KC" --sign "AppMover Local Signing" "$APP"
else
  codesign --force --deep --sign - "$APP"
fi
echo "INSTALLED $APP"
