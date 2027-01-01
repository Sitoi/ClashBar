#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="${APP_NAME:-ClashBar}"
BUNDLE_ID="${BUNDLE_ID:-com.clashbar}"
APP_VERSION="${APP_VERSION:-0.1.0}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
TARGET_ARCH="${TARGET_ARCH:-}"
RELEASE_OPTIMIZE_FOR_SIZE="${RELEASE_OPTIMIZE_FOR_SIZE:-1}"
STRIP_BINARIES="${STRIP_BINARIES:-1}"
PREPROCESS_DIR="${PREPROCESS_DIR:-$ROOT/dist/preprocess}"
if [ "$TARGET_ARCH" = universal ]; then
  PREPROCESS_DIR="$PREPROCESS_DIR/universal"
fi
PREPROCESSED_ICON_PATH="${PREPROCESSED_ICON_PATH:-$PREPROCESS_DIR/${APP_NAME}.icns}"
PREPROCESSED_MIHOMO_PATH="${PREPROCESSED_MIHOMO_PATH:-$PREPROCESS_DIR/mihomo}"
REQUIRE_MIHOMO_BINARY="${REQUIRE_MIHOMO_BINARY:-1}"
BUNDLE_MIHOMO_BINARY="${BUNDLE_MIHOMO_BINARY:-1}"

APP="$ROOT/dist/${APP_NAME}.app"
HELPER_LABEL="com.clashbar.proxyhelper"
HELPER_PLIST_SOURCE="$ROOT/Sources/ProxyHelper/LaunchDaemons/${HELPER_LABEL}.plist"

cd "$ROOT"

BUILD_ARGS=(-c release)
STRIP_ARGS=(-S -x)
if [ "$RELEASE_OPTIMIZE_FOR_SIZE" = "1" ]; then
  BUILD_ARGS+=(-Xswiftc -Osize)
  # Share repeated code across source files and shorten nested SwiftUI type references.
  # Swift frontend options vary between Xcode releases. Keep -Osize as the fallback.
  frontend_options="$(swiftc -frontend -help-hidden)"
  for option in -enable-single-module-llvm-emission -enable-experimental-opaque-type-erasure; do
    if grep -Eq "^[[:space:]]+$option([[:space:]]|$)" <<< "$frontend_options"; then
      BUILD_ARGS+=(-Xswiftc -Xfrontend -Xswiftc "$option")
    fi
  done
  # Under Rosetta the shell architecture can differ from Swift's default target.
  build_target="${TARGET_ARCH:-$(swiftc -print-target-info | plutil -extract target.triple raw -o - -)}"
  if [ "${build_target%%-*}" = x86_64 ]; then
    # Both binaries are executables. Keep imports and globals referenced by dynamic libraries.
    STRIP_ARGS=(-u -r)
    # Limit repeated inlining on Intel without disabling small-function inlining.
    inline_option=-sil-inline-caller-benefit-reduction-factor
    if grep -Eq "^[[:space:]]+$inline_option[[:space:]]" <<< "$frontend_options"; then
      BUILD_ARGS+=(-Xswiftc -Xfrontend -Xswiftc "$inline_option" -Xswiftc -Xfrontend -Xswiftc 8)
    fi
  fi
fi
if [ "$TARGET_ARCH" = universal ]; then
  BUILD_ARGS+=(--arch arm64 --arch x86_64)
elif [ -n "$TARGET_ARCH" ]; then
  BUILD_ARGS+=(--arch "$TARGET_ARCH")
fi
swift build "${BUILD_ARGS[@]}"

BIN_DIR="$(swift build "${BUILD_ARGS[@]}" --show-bin-path)"
BIN="$BIN_DIR/ClashBar"
RESOURCE_BUNDLE="$BIN_DIR/ClashBar_ClashBar.bundle"
HELPER_BIN="$BIN_DIR/ClashBarProxyHelper"

artifact_size_bytes() {
  stat -f%z "$1"
}

format_bytes() {
  local bytes="${1:-0}"
  awk -v bytes="$bytes" '
    BEGIN {
      split("B KiB MiB GiB TiB", units, " ")
      size = bytes + 0
      idx = 1
      while (size >= 1024 && idx < 5) {
        size /= 1024
        idx++
      }
      if (idx == 1) {
        printf "%d %s", size, units[idx]
      } else {
        printf "%.1f %s", size, units[idx]
      }
    }
  '
}

print_artifact_size() {
  local label="$1"
  local path="$2"
  local bytes
  bytes="$(artifact_size_bytes "$path")"
  echo "$label: $(format_bytes "$bytes") ($bytes bytes)"
}

strip_binary_if_enabled() {
  local label="$1"
  local path="$2"

  if [ "$STRIP_BINARIES" != "1" ]; then
    print_artifact_size "$label (strip disabled)" "$path"
    return
  fi

  if ! command -v strip >/dev/null 2>&1; then
    echo "strip command not found while STRIP_BINARIES=1." >&2
    exit 1
  fi

  local before_bytes
  local after_bytes
  before_bytes="$(artifact_size_bytes "$path")"
  strip "${STRIP_ARGS[@]}" "$path"
  after_bytes="$(artifact_size_bytes "$path")"
  echo "$label stripped: $(format_bytes "$before_bytes") -> $(format_bytes "$after_bytes")"
}

if [ ! -f "$BIN" ]; then
  echo "Build output not found: $BIN" >&2
  exit 1
fi
if [ ! -d "$RESOURCE_BUNDLE" ]; then
  echo "Resource bundle not found: $RESOURCE_BUNDLE" >&2
  exit 1
fi
if [ ! -f "$HELPER_BIN" ]; then
  echo "Helper build output not found: $HELPER_BIN" >&2
  exit 1
fi
if [ ! -f "$HELPER_PLIST_SOURCE" ]; then
  echo "Helper plist not found: $HELPER_PLIST_SOURCE" >&2
  exit 1
fi

MIHOMO_SOURCE_PATH=""
if [ "$BUNDLE_MIHOMO_BINARY" = "1" ]; then
  LOCAL_MIHOMO="$ROOT/Sources/ClashBar/Resources/bin/mihomo"
  if [ -s "$PREPROCESSED_MIHOMO_PATH" ]; then
    MIHOMO_SOURCE_PATH="$PREPROCESSED_MIHOMO_PATH"
  elif [ -s "$LOCAL_MIHOMO" ]; then
    MIHOMO_SOURCE_PATH="$LOCAL_MIHOMO"
  elif [ "$REQUIRE_MIHOMO_BINARY" = "1" ]; then
    echo "Missing mihomo. Run Scripts/preprocess.sh before packaging." >&2
    exit 1
  else
    echo "Warning: no mihomo binary found. Packaging without a core." >&2
  fi
fi

if [ "$TARGET_ARCH" = universal ]; then
  for binary in "$BIN" "$HELPER_BIN" "$MIHOMO_SOURCE_PATH"; do
    [ -n "$binary" ] || continue
    for arch in arm64 x86_64; do
      lipo -verify_arch "$arch" "$binary" || { echo "Missing $arch in $binary" >&2; exit 1; }
    done
  done
fi

rm -rf "$APP"
mkdir -p \
  "$APP/Contents/MacOS" \
  "$APP/Contents/Resources" \
  "$APP/Contents/Library/HelperTools" \
  "$APP/Contents/Library/LaunchDaemons"

cp "$BIN" "$APP/Contents/MacOS/ClashBar"
chmod +x "$APP/Contents/MacOS/ClashBar"

cp -R "$RESOURCE_BUNDLE" "$APP/Contents/Resources/ClashBar_ClashBar.bundle"
# Older incremental builds may retain raw or compressed payloads inside SwiftPM's resource bundle.
find "$APP/Contents/Resources" -type f \( -name mihomo -o -name mihomo.gz \) -delete

BUNDLES_MIHOMO_CORE_PLIST_VALUE="<false/>"
if [ -n "$MIHOMO_SOURCE_PATH" ]; then
  MIHOMO_INSTALL_PATH="$APP/Contents/Resources/bin/mihomo.gz"
  mkdir -p "$(dirname "$MIHOMO_INSTALL_PATH")"
  gzip -9 -n -c "$MIHOMO_SOURCE_PATH" > "$MIHOMO_INSTALL_PATH"
  chmod 644 "$MIHOMO_INSTALL_PATH"
  BUNDLES_MIHOMO_CORE_PLIST_VALUE="<true/>"
  print_artifact_size "Bundled mihomo" "$MIHOMO_INSTALL_PATH"
fi

cp "$HELPER_BIN" "$APP/Contents/Library/HelperTools/$HELPER_LABEL"
chmod +x "$APP/Contents/Library/HelperTools/$HELPER_LABEL"
cp "$HELPER_PLIST_SOURCE" "$APP/Contents/Library/LaunchDaemons/${HELPER_LABEL}.plist"

print_artifact_size "Main binary before strip" "$APP/Contents/MacOS/ClashBar"
print_artifact_size "Helper binary before strip" "$APP/Contents/Library/HelperTools/$HELPER_LABEL"
strip_binary_if_enabled "Main binary" "$APP/Contents/MacOS/ClashBar"
strip_binary_if_enabled "Helper binary" "$APP/Contents/Library/HelperTools/$HELPER_LABEL"

ICON_PLIST_ENTRY=""
if [ -f "$PREPROCESSED_ICON_PATH" ]; then
  cp "$PREPROCESSED_ICON_PATH" "$APP/Contents/Resources/${APP_NAME}.icns"
  ICON_PLIST_ENTRY="<key>CFBundleIconFile</key><string>${APP_NAME}.icns</string>"
else
  echo "Warning: preprocessed icon not found at $PREPROCESSED_ICON_PATH"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>${APP_NAME}</string>
<key>CFBundleDisplayName</key><string>${APP_NAME}</string>
<key>CFBundleExecutable</key><string>ClashBar</string>
<key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>${APP_VERSION}</string>
<key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
$ICON_PLIST_ENTRY
<key>ClashBarBundlesMihomoCore</key>${BUNDLES_MIHOMO_CORE_PLIST_VALUE}
<key>NSLocationWhenInUseUsageDescription</key><string>ClashBar uses your current Wi-Fi name to switch proxy config profiles automatically.</string>
<key>NSAppTransportSecurity</key>
<dict>
<key>NSAllowsArbitraryLoads</key><true/>
</dict>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST

CODESIGN_IDENTITY="${CODESIGN_IDENTITY:--}"

if command -v codesign >/dev/null 2>&1; then
  codesign --force --identifier "$HELPER_LABEL" --sign "$CODESIGN_IDENTITY" "$APP/Contents/Library/HelperTools/$HELPER_LABEL"
  codesign --force --sign "$CODESIGN_IDENTITY" "$APP"
  codesign --verify --strict -R="identifier \"$HELPER_LABEL\"" "$APP/Contents/Library/HelperTools/$HELPER_LABEL"
fi

echo "Built app: $APP"
app_bytes="$(find "$APP" -type f -exec stat -f%z {} + | awk '{sum += $1} END {printf "%.0f", sum}')"
echo "Packaged app size: $(format_bytes "$app_bytes") ($app_bytes bytes)"
