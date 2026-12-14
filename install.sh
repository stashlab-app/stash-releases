#!/usr/bin/env bash
# Stash. — one-line macOS installer
#
#   curl -fsSL https://raw.githubusercontent.com/stashlab-app/stash-releases/main/install.sh | bash
#
# What this script does, in order:
#   1. Checks that this is an Apple Silicon Mac.
#   2. Asks the GitHub API for the latest release and its .dmg asset,
#      including the SHA-256 digest GitHub recorded for that file.
#   3. Downloads the .dmg and refuses to continue unless its SHA-256 matches.
#   4. Copies the app into a staging folder next to the install location.
#   5. Quits a running Stash. and waits until it has really exited.
#   6. Swaps the staged copy into place; if anything fails, the old copy is
#      put back, so you never end up with a half-installed app.
#
# Written for the bash 3.2 that ships with macOS.

set -euo pipefail

REPO="stashlab-app/stash-releases"
APP_NAME="Stash.app"
INSTALL_DIR="/Applications"
QUIT_TIMEOUT_SECONDS=20

say()  { printf -- '-> %s\n' "$*"; }
warn() { printf -- 'Warning: %s\n' "$*" >&2; }
die()  { printf -- '\nError: %s\n' "$*" >&2; exit 1; }

echo ""
echo "  Stash. — macOS Installer"
echo "  ------------------------"
echo ""

# ---------------------------------------------------------------------------
# 1. Verify macOS & architecture
# ---------------------------------------------------------------------------
[ "$(uname -s)" = "Darwin" ] || die "Stash. is only supported on macOS."

ARCH="$(uname -m)"
if [ "$ARCH" != "arm64" ]; then
  die "Current Stash. Beta builds only support Apple Silicon (M1/M2/M3/M4). Detected architecture: ${ARCH}"
fi

for tool in curl shasum hdiutil ditto osascript; do
  command -v "$tool" >/dev/null 2>&1 || die "Required tool '${tool}' was not found."
done

# ---------------------------------------------------------------------------
# 2. Find the latest release, its .dmg asset and that asset's SHA-256
# ---------------------------------------------------------------------------
# Prints "<url> <sha256>" for the first .dmg asset in the release JSON passed
# through $STASH_RELEASE_JSON. Accepts either a single release object or a
# list of releases (newest first). JSON is parsed with JavaScript for
# Automation, which ships with every macOS, so no jq/python is required.
pick_dmg_asset() {
  STASH_RELEASE_JSON="$1" osascript -l JavaScript <<'JXA' 2>/dev/null
ObjC.import('stdlib');
function run() {
  var data;
  try { data = JSON.parse($.getenv('STASH_RELEASE_JSON')); } catch (e) { return ''; }
  var releases = Array.isArray(data) ? data : [data];
  for (var i = 0; i < releases.length; i++) {
    var r = releases[i];
    if (!r || r.draft) continue;
    var assets = r.assets || [];
    for (var j = 0; j < assets.length; j++) {
      var a = assets[j];
      if (!/\.dmg$/i.test(a.name || '')) continue;
      if (!/^https:\/\/github\.com\//.test(a.browser_download_url || '')) continue;
      var m = /^sha256:([0-9a-f]{64})$/i.exec(a.digest || '');
      return a.browser_download_url + ' ' + (m ? m[1].toLowerCase() : '-');
    }
  }
  return '';
}
JXA
}

say "Checking latest release from github.com/${REPO}..."
API_JSON="$(curl -fsSL --proto '=https' --retry 2 "https://api.github.com/repos/${REPO}/releases/latest" 2>/dev/null || true)"
ASSET="$( [ -n "$API_JSON" ] && pick_dmg_asset "$API_JSON" || true)"

if [ -z "$ASSET" ]; then
  # No stable release with a .dmg yet: fall back to the newest releases,
  # which may include pre-releases.
  API_JSON="$(curl -fsSL --proto '=https' --retry 2 "https://api.github.com/repos/${REPO}/releases?per_page=5" 2>/dev/null || true)"
  ASSET="$( [ -n "$API_JSON" ] && pick_dmg_asset "$API_JSON" || true)"
fi

if [ -z "$ASSET" ]; then
  die "Could not find a .dmg release asset on github.com/${REPO}.
       GitHub may be rate-limiting this network (60 requests per hour).
       Please try again later, or download manually from https://github.com/${REPO}/releases"
fi

DMG_URL="${ASSET%% *}"
EXPECTED_SHA256="${ASSET##* }"
DMG_NAME="$(basename "$DMG_URL")"
say "Found: ${DMG_NAME}"

if [ "$EXPECTED_SHA256" = "-" ]; then
  die "GitHub did not provide a SHA-256 checksum for ${DMG_NAME}, so the download cannot be verified.
       Installation was stopped to keep your Mac safe. Please report this at https://github.com/${REPO}/issues"
fi

# ---------------------------------------------------------------------------
# 3. Temporary workspace & cleanup
# ---------------------------------------------------------------------------
TMP_DIR="$(mktemp -d /tmp/stash-install.XXXXXX)"
MOUNT_DIR="${TMP_DIR}/mnt"
DMG_PATH="${TMP_DIR}/${DMG_NAME}"
mkdir -p "$MOUNT_DIR"

STAGE_DIR=""     # staging folder inside the install location
BACKUP_PATH=""   # where the previous version is parked during the swap
SWAP_DONE=0

cleanup() {
  status=$?
  # Roll back: if the old app was moved aside but the new one is not in
  # place, put the old one back.
  if [ "$SWAP_DONE" -ne 1 ] && [ -n "$BACKUP_PATH" ] && [ -e "$BACKUP_PATH" ] && [ ! -e "${INSTALL_PATH:-}" ]; then
    mv "$BACKUP_PATH" "$INSTALL_PATH" 2>/dev/null && warn "Install failed. Your previous version was restored."
  fi
  if mount | grep -q "$MOUNT_DIR"; then
    hdiutil detach "$MOUNT_DIR" -quiet 2>/dev/null || hdiutil detach "$MOUNT_DIR" -force -quiet 2>/dev/null || true
  fi
  [ "$SWAP_DONE" -eq 1 ] && [ -n "$BACKUP_PATH" ] && rm -rf "$BACKUP_PATH" 2>/dev/null
  [ -n "$STAGE_DIR" ] && rm -rf "$STAGE_DIR"
  rm -rf "$TMP_DIR"
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

# ---------------------------------------------------------------------------
# 4. Download & verify
# ---------------------------------------------------------------------------
say "Downloading ${DMG_NAME}..."
curl -fL --proto '=https' --retry 3 --progress-bar "$DMG_URL" -o "$DMG_PATH"

say "Verifying SHA-256 checksum..."
ACTUAL_SHA256="$(shasum -a 256 "$DMG_PATH" | awk '{print tolower($1)}')"
if [ "$ACTUAL_SHA256" != "$EXPECTED_SHA256" ]; then
  die "Checksum mismatch for ${DMG_NAME}.
       Expected: ${EXPECTED_SHA256}
       Got:      ${ACTUAL_SHA256}
       The download may be corrupted or tampered with. Nothing was installed."
fi
say "Checksum OK"

# ---------------------------------------------------------------------------
# 5. Mount & inspect
# ---------------------------------------------------------------------------
say "Mounting installer..."
hdiutil attach "$DMG_PATH" -nobrowse -readonly -noautoopen -mountpoint "$MOUNT_DIR" -quiet \
  || die "Could not open ${DMG_NAME}. The file may be damaged."

SRC_APP="${MOUNT_DIR}/${APP_NAME}"
[ -d "$SRC_APP" ] || die "${APP_NAME} was not found inside ${DMG_NAME}."

PLIST="${SRC_APP}/Contents/Info.plist"
read_plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$PLIST" 2>/dev/null || true; }
BUNDLE_ID="$(read_plist CFBundleIdentifier)"
EXEC_NAME="$(read_plist CFBundleExecutable)"
NEW_VERSION="$(read_plist CFBundleShortVersionString)"
EXEC_NAME="${EXEC_NAME:-Stash}"

[ -x "${SRC_APP}/Contents/MacOS/${EXEC_NAME}" ] || die "${APP_NAME} inside ${DMG_NAME} looks incomplete."

# ---------------------------------------------------------------------------
# 6. Pick install location & stage the new copy next to it
# ---------------------------------------------------------------------------
if [ ! -w "$INSTALL_DIR" ]; then
  INSTALL_DIR="${HOME}/Applications"
  mkdir -p "$INSTALL_DIR"
  warn "/Applications is not writable, installing to ${INSTALL_DIR} instead."
fi
INSTALL_PATH="${INSTALL_DIR}/${APP_NAME}"

# The staging folder sits in the same folder as the final app, so the
# final step is a rename on the same disk, not a slow copy.
STAGE_DIR="$(mktemp -d "${INSTALL_DIR}/.stash-install.XXXXXX")"
STAGED_APP="${STAGE_DIR}/${APP_NAME}"

say "Preparing ${APP_NAME}${NEW_VERSION:+ ${NEW_VERSION}}..."
ditto "$SRC_APP" "$STAGED_APP" || die "Could not copy ${APP_NAME} (is the disk full?). Your current version was not touched."
[ -x "${STAGED_APP}/Contents/MacOS/${EXEC_NAME}" ] || die "The copied app is incomplete. Your current version was not touched."

# Unsigned beta: remove only the quarantine flag so Gatekeeper lets it open.
xattr -dr com.apple.quarantine "$STAGED_APP" 2>/dev/null || true

# ---------------------------------------------------------------------------
# 7. Quit a running Stash. and wait until it has really exited
# ---------------------------------------------------------------------------
is_running() { pgrep -x "$EXEC_NAME" >/dev/null 2>&1; }

ask_yes_no() {
  # Reads from the terminal, since stdin is this script when piped to bash.
  answer=""
  { printf '%s [y/N] ' "$1" > /dev/tty && read -r answer < /dev/tty; } 2>/dev/null || return 1
  case "$answer" in y|Y|yes|YES) return 0 ;; *) return 1 ;; esac
}

if is_running; then
  say "Closing Stash. (please save any open work)..."
  if [ -n "$BUNDLE_ID" ]; then
    osascript -e "tell application id \"${BUNDLE_ID}\" to quit" >/dev/null 2>&1 || true
  else
    osascript -e 'tell application "Stash" to quit' >/dev/null 2>&1 || true
  fi

  waited=0
  while is_running && [ "$waited" -lt "$QUIT_TIMEOUT_SECONDS" ]; do
    sleep 1
    waited=$((waited + 1))
  done

  if is_running; then
    if ask_yes_no "Stash. is still open (it may be waiting on a dialog). Force quit it? Unsaved changes will be lost."; then
      pkill -x "$EXEC_NAME" 2>/dev/null || true
      sleep 2
      is_running && pkill -9 -x "$EXEC_NAME" 2>/dev/null || true
      sleep 1
    fi
    is_running && die "Stash. is still running. Quit it, then run this installer again. Nothing was changed."
  fi
fi

# ---------------------------------------------------------------------------
# 8. Swap the new version into place (with rollback)
# ---------------------------------------------------------------------------
say "Installing to ${INSTALL_PATH}..."
if [ -e "$INSTALL_PATH" ] || [ -L "$INSTALL_PATH" ]; then
  # Park the old copy beside it (same folder, so this is a plain rename).
  BACKUP_PATH="${STAGE_DIR}.previous.app"
  mv "$INSTALL_PATH" "$BACKUP_PATH" || die "Could not move the current version aside. Nothing was changed."
fi
mv "$STAGED_APP" "$INSTALL_PATH" || die "Could not move the new version into place."
SWAP_DONE=1
# cleanup removes the previous version and the staging folder.

echo ""
echo "  Stash.${NEW_VERSION:+ ${NEW_VERSION}} installed successfully at ${INSTALL_PATH}"
echo "  Launching Stash...."
echo ""

open "$INSTALL_PATH" || warn "Could not launch Stash. automatically. Open it from ${INSTALL_DIR}."
