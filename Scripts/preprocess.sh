#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="${APP_NAME:-ClashBar}"
TARGET_ARCH="${TARGET_ARCH:-}"
MIHOMO_REPO="${MIHOMO_REPO:-MetaCubeX/mihomo}"
MIHOMO_VERSION="${MIHOMO_VERSION:-}"
DOWNLOAD_MIHOMO="${DOWNLOAD_MIHOMO:-1}"
REUSE_LOCAL_MIHOMO="${REUSE_LOCAL_MIHOMO:-1}"
PREPARE_MIHOMO_BINARY="${PREPARE_MIHOMO_BINARY:-1}"
PREPROCESS_DIR="${PREPROCESS_DIR:-$ROOT/dist/preprocess}"
if [ "$TARGET_ARCH" = universal ]; then
  PREPROCESS_DIR="$PREPROCESS_DIR/universal"
fi

MIHOMO_RESOURCE_PATH="$ROOT/Sources/ClashBar/Resources/bin/mihomo"
PREPROCESSED_MIHOMO_PATH="$PREPROCESS_DIR/mihomo"
ICON_SOURCE="$ROOT/Sources/ClashBar/Resources/Assets.xcassets/BrandLogo.imageset/logo.png"
PREPROCESSED_ICON_PATH="$PREPROCESS_DIR/${APP_NAME}.icns"
MIHOMO_TMP_DIR=""

cleanup() {
  if [ -n "$MIHOMO_TMP_DIR" ]; then
    rm -rf "$MIHOMO_TMP_DIR"
  fi
}
trap cleanup EXIT

mkdir -p "$PREPROCESS_DIR"

resolve_target_arch() {
  local requested="$TARGET_ARCH"
  if [ -z "$requested" ]; then
    requested="$(uname -m)"
  fi

  case "$requested" in
    x86_64 | amd64) echo "x86_64" ;;
    arm64 | aarch64) echo "arm64" ;;
    universal) echo "universal" ;;
    *)
      echo "Unsupported architecture for mihomo asset selection: $requested" >&2
      exit 1
      ;;
  esac
}

resolve_mihomo_asset_candidates() {
  local arch="$1"
  case "$arch" in
    x86_64)
      cat <<EOF
mihomo-darwin-amd64-v2-go122-${MIHOMO_VERSION}.gz
mihomo-darwin-amd64-${MIHOMO_VERSION}.gz
EOF
      ;;
    arm64)
      cat <<EOF
mihomo-darwin-arm64-go122-${MIHOMO_VERSION}.gz
mihomo-darwin-arm64-${MIHOMO_VERSION}.gz
EOF
      ;;
    *)
      echo "Unsupported architecture for mihomo asset selection: $arch" >&2
      exit 1
      ;;
  esac
}

resolve_mihomo_version() {
  if [ -z "$MIHOMO_VERSION" ]; then
    MIHOMO_VERSION="$(curl -fsSL "https://github.com/${MIHOMO_REPO}/releases/latest/download/version.txt" | tr -d '\r\n')"
  fi

  if [[ "$MIHOMO_VERSION" != v* ]]; then
    MIHOMO_VERSION="v${MIHOMO_VERSION}"
  fi
}

download_mihomo_binary() {
  local arch="$1"
  local output="$2"
  local base_url="https://github.com/${MIHOMO_REPO}/releases/download/${MIHOMO_VERSION}"
  local archive_path=""
  local extracted_path=""
  local asset_name=""
  local candidate=""
  local candidate_url=""

  archive_path="$MIHOMO_TMP_DIR/mihomo.gz"
  extracted_path="$MIHOMO_TMP_DIR/mihomo"

  while IFS= read -r candidate; do
    [ -n "$candidate" ] || continue
    candidate_url="${base_url}/${candidate}"
    if curl -fsSL "$candidate_url" -o "$archive_path"; then
      asset_name="$candidate"
      break
    fi
  done < <(resolve_mihomo_asset_candidates "$arch")

  if [ -z "$asset_name" ]; then
    echo "Failed to download mihomo asset for arch: $arch (version: $MIHOMO_VERSION)." >&2
    echo "Tried candidates:" >&2
    resolve_mihomo_asset_candidates "$arch" | sed 's/^/  - /' >&2
    exit 1
  fi

  gunzip -c "$archive_path" > "$extracted_path"
  lipo -verify_arch "$arch" "$extracted_path"
  install -m 755 "$extracted_path" "$output"

  echo "Prepared mihomo asset: $asset_name"
}

supports_arch() {
  if [ "$1" = universal ]; then
    lipo -verify_arch arm64 "$2" && lipo -verify_arch x86_64 "$2"
  else
    lipo -verify_arch "$1" "$2"
  fi
}

prepare_mihomo() {
  local arch
  arch="$(resolve_target_arch)"

  if [ "$REUSE_LOCAL_MIHOMO" = "1" ] && [ -f "$MIHOMO_RESOURCE_PATH" ] &&
    supports_arch "$arch" "$MIHOMO_RESOURCE_PATH" 2>/dev/null; then
    install -m 755 "$MIHOMO_RESOURCE_PATH" "$PREPROCESSED_MIHOMO_PATH"
    echo "Prepared mihomo from local resource: $MIHOMO_RESOURCE_PATH"
    echo "Prepared mihomo path: $PREPROCESSED_MIHOMO_PATH"
  elif [ "$REUSE_LOCAL_MIHOMO" = "1" ] && [ -z "$MIHOMO_VERSION" ] &&
    [ -f "$PREPROCESSED_MIHOMO_PATH" ] && supports_arch "$arch" "$PREPROCESSED_MIHOMO_PATH" 2>/dev/null; then
    echo "Reusing prepared mihomo for $arch"
  else
    if [ "$DOWNLOAD_MIHOMO" != "1" ]; then
      echo "Local mihomo binary is missing or invalid, and DOWNLOAD_MIHOMO=$DOWNLOAD_MIHOMO." >&2
      echo "Provide a real Mach-O binary at $MIHOMO_RESOURCE_PATH or enable download." >&2
      exit 1
    fi

    resolve_mihomo_version
    MIHOMO_TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/${APP_NAME}.mihomo.XXXXXX")"
    if [ "$arch" = universal ]; then
      download_mihomo_binary arm64 "$MIHOMO_TMP_DIR/arm64"
      download_mihomo_binary x86_64 "$MIHOMO_TMP_DIR/x86_64"
      lipo -create "$MIHOMO_TMP_DIR/arm64" "$MIHOMO_TMP_DIR/x86_64" -output "$MIHOMO_TMP_DIR/universal"
      install -m 755 "$MIHOMO_TMP_DIR/universal" "$PREPROCESSED_MIHOMO_PATH"
    else
      download_mihomo_binary "$arch" "$PREPROCESSED_MIHOMO_PATH"
    fi
  fi

  if ! supports_arch "$arch" "$PREPROCESSED_MIHOMO_PATH"; then
    echo "Prepared mihomo does not support $arch: $PREPROCESSED_MIHOMO_PATH" >&2
    exit 1
  fi
}

prepare_icon() {
  if [ ! -f "$ICON_SOURCE" ]; then
    echo "Warning: app icon source not found at $ICON_SOURCE"
    return
  fi

  local iconset_work_dir
  local iconset_dir
  iconset_work_dir="$(mktemp -d "${TMPDIR:-/tmp}/clashbar.iconset.XXXXXX")"
  iconset_dir="${iconset_work_dir}.iconset"
  mv "$iconset_work_dir" "$iconset_dir"

  for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$ICON_SOURCE" --out "$iconset_dir/icon_${size}x${size}.png" >/dev/null
    # local double_size
    # double_size=$((size * 2))
    # sips -z "$double_size" "$double_size" "$ICON_SOURCE" --out "$iconset_dir/icon_${size}x${size}@2x.png" >/dev/null
  done

  if iconutil --convert icns "$iconset_dir" --output "$PREPROCESSED_ICON_PATH"; then
    echo "Prepared app icon: $PREPROCESSED_ICON_PATH"
  else
    echo "Warning: failed to generate .icns from $ICON_SOURCE"
    rm -f "$PREPROCESSED_ICON_PATH"
  fi

  rm -rf "$iconset_dir"
}

if [ "$PREPARE_MIHOMO_BINARY" = "1" ]; then
  prepare_mihomo
else
  rm -f "$PREPROCESSED_MIHOMO_PATH"
  echo "Skipping mihomo preprocessing because PREPARE_MIHOMO_BINARY=$PREPARE_MIHOMO_BINARY"
fi
prepare_icon
