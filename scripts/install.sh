#!/usr/bin/env bash
# KeebLock installer — copies the built app to /Applications.
#
# Usage (from repo root):
#   scripts/install.sh                          # build first, then install
#   scripts/install.sh -y                       # skip the replace prompt
#   scripts/install.sh /path/to/KeebLock.app    # explicit source

set -euo pipefail

APP_NAME="KeebLock.app"
DEST="/Applications/$APP_NAME"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(dirname "$SCRIPT_DIR")"

# Parse args: -y/--yes/--force skips the replace prompt; a non-flag arg is an
# explicit source bundle path.
ASSUME_YES=0
APP_SRC=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        -y|--yes|--force) ASSUME_YES=1; shift ;;
        -*) echo "error: unknown option: $1" >&2; exit 1 ;;
        *) APP_SRC="$1"; shift ;;
    esac
done

# Resolve source — explicit arg wins, else the most recent build. Compared by
# executable: the bundle directory's own mtime doesn't change on a rebuild.
# `build.sh test` leaves its test bundle inside the Debug app; that is not a
# build to install, and the next plain build removes it again.
TEST_BUILD=""
if [[ -z "$APP_SRC" ]]; then
    for candidate in \
        "$REPO_ROOT/build/DerivedData/Build/Products/Release/$APP_NAME" \
        "$REPO_ROOT/build/DerivedData/Build/Products/Debug/$APP_NAME"; do
        [[ -d "$candidate" ]] || continue
        if [[ -d "$candidate/Contents/PlugIns/KeebLockTests.xctest" ]]; then
            TEST_BUILD="$candidate"
            continue
        fi
        if [[ -z "$APP_SRC" \
            || "$candidate/Contents/MacOS/KeebLock" -nt "$APP_SRC/Contents/MacOS/KeebLock" ]]; then
            APP_SRC="$candidate"
        fi
    done
fi

if [[ -n "$TEST_BUILD" ]]; then
    echo "note: ignoring the Debug build — it was last built by 'build.sh test'." >&2
    echo "      Run scripts/build.sh first if you want to install the current code." >&2
    if [[ -n "$APP_SRC" \
        && "$TEST_BUILD/Contents/MacOS/KeebLock" -nt "$APP_SRC/Contents/MacOS/KeebLock" ]]; then
        echo "error: the only other build is older: $APP_SRC" >&2
        echo "       To install that one anyway, pass its path." >&2
        exit 1
    fi
fi

if [[ -z "${APP_SRC:-}" || ! -d "$APP_SRC" ]]; then
    echo "error: cannot find $APP_NAME — build the project first:"
    echo "  scripts/build.sh"
    exit 1
fi

echo "KeebLock Installer"
echo "=================="
echo "Source:      $APP_SRC"
echo "Destination: $DEST"
echo ""

# Verify we can write to /Applications before any destructive step. Without
# this the script would quit the running instance and rm -rf the old bundle,
# then fail the copy with a raw errno — leaving the user with no app at all.
if [[ ! -w "/Applications" ]]; then
    echo "error: no write permission for /Applications." >&2
    echo "  Re-run with elevated privileges:  sudo scripts/install.sh" >&2
    echo "  Or install into your home folder:  ditto \"$APP_SRC\" ~/Applications/$APP_NAME" >&2
    exit 1
fi

if [[ -d "$DEST" ]]; then
    echo "KeebLock is already installed."
    if [[ "$ASSUME_YES" -eq 1 ]]; then
        echo "→ --yes: replacing without prompt."
    else
        read -rp "Replace existing installation? [y/N] " confirm
        [[ "$confirm" =~ ^[Yy]$ ]] || { echo "Aborted."; exit 0; }
    fi
    # Quit if running so we can replace the bundle safely.
    if pgrep -xq "KeebLock" 2>/dev/null; then
        echo "→ Quitting running instance..."
        osascript -e 'tell application "KeebLock" to quit' 2>/dev/null || pkill -x KeebLock 2>/dev/null || true
        sleep 1
    fi
fi

echo "→ Copying to /Applications..."
# `ditto` (not `cp -r`) preserves the bundle's extended attributes and
# code-signature metadata faithfully — the same tool release.sh uses for
# packaging. `cp -r` can drop xattrs and risks disturbing signing data.
# Copied aside first, so a failed copy leaves the installed app in place.
STAGING="$(mktemp -d "$(dirname "$DEST")/.KeebLock-install.XXXXXX")"
trap 'rm -rf "$STAGING"' EXIT
ditto "$APP_SRC" "$STAGING/$APP_NAME"
rm -rf "$DEST"
mv "$STAGING/$APP_NAME" "$DEST"
echo "→ Done."
echo ""
echo "Next: open KeebLock and grant Accessibility permission when prompted."
echo "  System Settings → Privacy & Security → Accessibility → KeebLock ✓"
echo "  (newer macOS versions call it \"System & App Protection Override\")"
