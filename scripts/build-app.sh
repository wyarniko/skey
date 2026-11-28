#!/usr/bin/env bash
# Builds the skey and skeyctl products and assembles build/skey.app (skeyctl goes to Contents/MacOS/skeyctl).
# Only builds and bundles: it never opens the app (scripts/run.sh does).
#
#   scripts/build-app.sh [debug|release]      (default: release)
#
# Signing: ad-hoc by default. Set SKEY_SIGN_IDENTITY to a codesigning identity (for example a self-signed
# "skey dev" certificate from Keychain Access) to keep the same identity across rebuilds, so the
# Accessibility permission survives them.
set -euo pipefail

CONFIG="${1:-release}"
case "$CONFIG" in
  debug|release) ;;
  *) echo "usage: $0 [debug|release]" >&2; exit 2 ;;
esac

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

BUNDLE_ID="dev.skey.app"
IDENTITY="${SKEY_SIGN_IDENTITY:--}"
APP="$ROOT/build/skey.app"

echo "==> Building skey and skeyctl ($CONFIG)"
# The plain `swift` on some machines is not the Swift toolchain; always go through xcrun.
xcrun swift build -c "$CONFIG" --product skey
xcrun swift build -c "$CONFIG" --product skeyctl
BIN_DIR="$(xcrun swift build -c "$CONFIG" --show-bin-path)"

echo "==> Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/skey" "$APP/Contents/MacOS/skey"
cp "$BIN_DIR/skeyctl" "$APP/Contents/MacOS/skeyctl"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"
# Everything else in Resources/ (icons, assets) goes to Contents/Resources.
find "$ROOT/Resources" -mindepth 1 -maxdepth 1 ! -name Info.plist ! -name '.DS_Store' \
  -exec cp -R {} "$APP/Contents/Resources/" \;
plutil -lint "$APP/Contents/Info.plist" >/dev/null

echo "==> Signing (identity: $IDENTITY)"
RUNTIME_ARGS=()
if [[ "$IDENTITY" != "-" ]]; then
  RUNTIME_ARGS+=(--options runtime)
fi
# Nested code first: the app's signature seals the already signed skeyctl.
codesign --force --sign "$IDENTITY" --identifier "$BUNDLE_ID.skeyctl" ${RUNTIME_ARGS[@]+"${RUNTIME_ARGS[@]}"} \
  "$APP/Contents/MacOS/skeyctl"
codesign --force --sign "$IDENTITY" --identifier "$BUNDLE_ID" ${RUNTIME_ARGS[@]+"${RUNTIME_ARGS[@]}"} "$APP"
codesign --verify --strict --verbose=2 "$APP"
codesign --verify --strict "$APP/Contents/MacOS/skeyctl"

echo
echo "Built $APP"
echo "skeyctl: $APP/Contents/MacOS/skeyctl (link it into PATH: ln -sf \"$APP/Contents/MacOS/skeyctl\" /usr/local/bin/skeyctl)"
if [[ "$IDENTITY" == "-" ]]; then
  cat <<'NOTE'
Note: this build is ad-hoc signed, so macOS sees a new app after every rebuild and the Accessibility
permission stops working although skey still looks enabled. Open System Settings → Privacy & Security →
Accessibility, remove skey with −, then add build/skey.app again (or set SKEY_SIGN_IDENTITY to a stable
codesigning identity).
NOTE
fi
