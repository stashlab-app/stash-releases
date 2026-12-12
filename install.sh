#!/usr/bin/env bash
set -euo pipefail

REPO="kitsadanpu-oss/stash-releases"
APP_NAME="Stash.app"
INSTALL_DIR="/Applications"
INSTALL_PATH="${INSTALL_DIR}/${APP_NAME}"

echo ""
echo "  Stash. — macOS Installer"
echo "  ------------------------"
echo ""

# 1. Verify macOS & architecture
if [ "$(uname -s)" != "Darwin" ]; then
  echo "Error: Stash. is only supported on macOS." >&2
  exit 1
fi

ARCH="$(uname -m)"
if [ "$ARCH" != "arm64" ]; then
  echo "Error: Current Stash. Beta builds only support Apple Silicon (M1/M2/M3/M4)." >&2
  echo "Detected architecture: ${ARCH}" >&2
  exit 1
fi

# 2. Fetch latest release DMG URL (supports both stable and pre-release tags)
echo "-> Checking latest release from github.com/${REPO}..."
API_JSON="$(curl -fsSL "https://api.github.com/repos/${REPO}/releases/latest" 2>/dev/null || true)"
DMG_URL="$(printf '%s' "$API_JSON" | grep -oE 'https://github\.com/[^"]+\.dmg' | head -n 1 || true)"

if [ -z "$DMG_URL" ]; then
  API_JSON="$(curl -fsSL "https://api.github.com/repos/${REPO}/releases?per_page=5" 2>/dev/null || true)"
  DMG_URL="$(printf '%s' "$API_JSON" | grep -oE 'https://github\.com/[^"]+\.dmg' | head -n 1 || true)"
fi

if [ -z "$DMG_URL" ]; then
  echo "Error: Could not find a .dmg release asset on github.com/${REPO}." >&2
  echo "Please check https://github.com/${REPO}/releases" >&2
  exit 1
fi

DMG_NAME="$(basename "$DMG_URL")"
echo "-> Found: ${DMG_NAME}"

# 3. Prepare temporary workspace & cleanup trap
TMP_DIR="$(mktemp -d /tmp/stash-install.XXXXXX)"
MOUNT_DIR="${TMP_DIR}/mnt"
DMG_PATH="${TMP_DIR}/${DMG_NAME}"
mkdir -p "$MOUNT_DIR"

cleanup() {
  if mount | grep -q "$MOUNT_DIR"; then
    hdiutil detach "$MOUNT_DIR" -quiet 2>/dev/null || hdiutil detach "$MOUNT_DIR" -force -quiet 2>/dev/null || true
  fi
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

# 4. Download DMG
echo "-> Downloading ${DMG_NAME}..."
curl -fL --progress-bar "$DMG_URL" -o "$DMG_PATH"

# 5. Mount DMG
echo "-> Mounting installer..."
hdiutil attach "$DMG_PATH" -nobrowse -readonly -mountpoint "$MOUNT_DIR" -quiet

if [ ! -d "${MOUNT_DIR}/${APP_NAME}" ]; then
  echo "Error: ${APP_NAME} was not found inside ${DMG_NAME}." >&2
  exit 1
fi

# 6. Close running instance if any
if pgrep -x "Stash" >/dev/null 2>&1; then
  echo "-> Closing running Stash. instance..."
  osascript -e 'tell application "Stash" to quit' 2>/dev/null || true
  sleep 1
fi

# 7. Install to /Applications (or ~/Applications if /Applications is not writable)
if [ ! -w "$INSTALL_DIR" ]; then
  INSTALL_DIR="${HOME}/Applications"
  INSTALL_PATH="${INSTALL_DIR}/${APP_NAME}"
  mkdir -p "$INSTALL_DIR"
fi

echo "-> Installing to ${INSTALL_PATH}..."
rm -rf "$INSTALL_PATH"
ditto "${MOUNT_DIR}/${APP_NAME}" "$INSTALL_PATH"

# 8. Clear macOS quarantine attribute so unsigned beta launches cleanly
xattr -cr "$INSTALL_PATH"

echo ""
echo "  Stash. installed successfully at ${INSTALL_PATH}"
echo "  Launching Stash...."
echo ""

open "$INSTALL_PATH"
