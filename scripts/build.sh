#!/usr/bin/env bash
# KeebLock build helper.
#
# Uses a project-local DerivedData path (build/DerivedData) so the build
# works under restricted sandboxes that can only write inside the project
# tree (e.g. Claude Code's default Bash sandbox).
#
# Auto-versioning: MARKETING_VERSION is derived from the latest git tag
# (e.g. v0.1.0 → 0.1.0), CFBundleVersion from `git rev-list --count HEAD`.
# These are passed to xcodebuild as command-line settings so pbxproj stays
# untouched. Override with VERSION=… BUILD=… env vars (release.sh does that
# to pin a build to a specific tag). Without git, falls back to 0.0.0-dev/1.
#
# Usage:
#   scripts/build.sh             # Debug build (default)
#   scripts/build.sh analyze     # static analyzer
#   scripts/build.sh clean       # remove local DerivedData
#   scripts/build.sh full        # Debug build with full xcodebuild log
#   scripts/build.sh release     # Release configuration (used by release.sh)
#   scripts/build.sh test        # run the KeebLockTests unit-test target
#
# Output is filtered to errors, warnings, and the final BUILD line. The
# script's exit code reflects xcodebuild's exit code.

# No `set -e` on purpose: xcodebuild's exit status is captured manually
# (status=$?) so the build log can be filtered and cleaned up before exiting
# with that status. A global `set -e` would abort before that handling runs.
set -uo pipefail

cd "$(dirname "$0")/.."

ACTION="${1:-build}"
DERIVED="build/DerivedData"

if [ "$ACTION" = "clean" ]; then
    rm -rf "$DERIVED"
    echo "Cleaned $DERIVED"
    exit 0
fi

FILTER=1
CONFIGURATION="Debug"
case "$ACTION" in
    full)    FILTER=0; ACTION="build" ;;
    release) ACTION="build"; CONFIGURATION="Release" ;;
    test)    ;; # xcodebuild's own `test` action; filter adds test-result lines
esac

# --- Codeword/manifest consistency guard -------------------------------------
# Fails the build if any word in Codewords.all lacks a knowledge entry in the
# bundled manifest (would render as an empty HUD stub). Stdlib-only; skipped
# with a warning if python3 is unavailable so the build still runs.
if command -v python3 >/dev/null 2>&1; then
    if ! python3 scripts/check_codewords.py; then
        echo "build.sh: codeword consistency check failed — aborting" >&2
        exit 1
    fi
else
    echo "build.sh: python3 not found — skipping codeword consistency check" >&2
fi

# --- Version derivation ------------------------------------------------------
VERSION="${VERSION:-}"
BUILD="${BUILD:-}"
if [ -z "$VERSION" ]; then
    VERSION="$(git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//')"
    [ -z "$VERSION" ] && VERSION="0.0.0-dev"
fi
if [ -z "$BUILD" ]; then
    BUILD="$(git rev-list --count HEAD 2>/dev/null || echo "1")"
fi
echo "Building $CONFIGURATION  $VERSION ($BUILD)"

LOG=$(mktemp) || { echo "build.sh: mktemp failed — cannot capture build log" >&2; exit 1; }
# -allowProvisioningUpdates is required: without it, xcodebuild reads a
# stale signing reference from the build cache and fails with "Signing
# certificate is invalid" even when the keychain has a fresh, valid
# Personal-Team cert. With the flag, xcodebuild re-resolves the identity
# against Xcode's account state on every build.
xcodebuild \
    -project KeebLock.xcodeproj \
    -scheme KeebLock \
    -configuration "$CONFIGURATION" \
    -derivedDataPath "$DERIVED" \
    -allowProvisioningUpdates \
    MARKETING_VERSION="$VERSION" \
    CURRENT_PROJECT_VERSION="$BUILD" \
    "$ACTION" >"$LOG" 2>&1
status=$?

# xcodebuild registers its product with macOS, which then shows up in Spotlight
# as a second KeebLock beside the installed one.
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
    -u "$PWD/$DERIVED/Build/Products/$CONFIGURATION/KeebLock.app" >/dev/null 2>&1

# Last 40 lines of stdin, saying so when that hides some.
cap() {
    awk '{ l[NR] = $0 }
         END { s = NR > 40 ? NR - 39 : 1
               if (s > 1) print "build.sh: " s - 1 " earlier line(s) hidden, full log: " log_path
               for (i = s; i <= NR; i++) print l[i] }' log_path="$LOG" -
}

if [ "$FILTER" = "1" ]; then
    # The test target is Swift Testing, not XCTest: its results arrive as
    # "Test run with N tests …" / "… recorded an issue at …" lines. XCTest's
    # own summary always reads "Executed 0 tests … passed" for this target —
    # even directly above "** TEST FAILED **" — so it is deliberately not
    # matched. The -v drops two toolchain lines that match error:/warning:
    # without saying anything about this project (the first only appears when
    # CoreSimulator is older than Xcode). It matches the exact messages, not the
    # tool names, so a real error from either tool still gets through.
    filtered="$(grep -E "error:|warning:|BUILD (SUCCEEDED|FAILED)|TEST (SUCCEEDED|FAILED)|ANALYZE (SUCCEEDED|FAILED)|recorded an issue|(Test|Suite) .* failed after|Test run with [0-9]+ tests?|Test case .* failed|^Undefined symbols|, referenced from:|^duplicate symbol|^ld: " "$LOG" \
        | grep -vE "sharedServiceContextForDeveloperDir:error:\] returned nil|warning: Metadata extraction skipped, no AppIntents\.framework")"
    if [ "$status" -eq 0 ]; then
        [ -n "$filtered" ] && printf '%s\n' "$filtered" | cap
    else
        # Cap only the warnings, and print them first: the one error: line
        # must not get cut off behind them.
        printf '%s\n' "$filtered" | awk '/warning:/ && !/error:/' | cap
        others="$(printf '%s\n' "$filtered" | awk '!/warning:/ || /error:/')"
        [ -n "$others" ] && printf '%s\n' "$others"
        # These lines say that the build failed, not why (the "No locator
        # class" one is Xcode plug-in noise). With nothing else to show — a
        # crash, launch or toolchain failure — fall back to the raw log.
        cause="$(printf '%s\n' "$others" | grep -vE '^\*\* |linker command failed|Test run with|No locator class for device extension')"
        if [ -z "$cause" ]; then
            echo "build.sh: xcodebuild failed without a recognised cause — raw log tail (full log: $LOG):" >&2
            tail -40 "$LOG" >&2
            exit "$status"
        fi
    fi
else
    cat "$LOG"
fi

# cap() may have pointed at the log.
[ "$(printf '%s\n' "${filtered:-}" | wc -l)" -gt 40 ] || rm -f "$LOG"
exit $status
