#!/usr/bin/env bash
# Cut a KeebLock release: build Release, package .zip, tag, publish on Forgejo.
#
# GitHub gets nothing from this: the script ends by printing the commands that
# publish the same tag, asset and notes there.
# Requires `tea` (Gitea/Forgejo CLI) configured for the current repo's remote.
#
# Usage:
#   scripts/release.sh 0.1.0
#   scripts/release.sh 0.1.0 --notes "Custom release notes"
#   RELEASE_LOGIN=<tea-login> scripts/release.sh 0.1.0   # author as a specific login
#
# Repo, host, and authoring identity are derived from `origin`; RELEASE_LOGIN
# overrides the tea login (defaults to tea's configured default login).
#
# Default release notes include the install instructions for Apple-Silicon
# Macs without notarisation (xattr workaround).

set -euo pipefail

cd "$(dirname "$0")/.."

VERSION="${1:-}"
shift || true
if [ -z "$VERSION" ]; then
    echo "usage: $(basename "$0") <version> [--notes \"...\"]" >&2
    echo "example: $(basename "$0") 0.1.0" >&2
    exit 2
fi
if ! [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "error: version must look like 0.1.0 (no leading 'v'), got '$VERSION'" >&2
    exit 2
fi

CUSTOM_NOTES=""
while [ $# -gt 0 ]; do
    case "$1" in
        --notes)
            if [ -z "${2:-}" ]; then
                echo "error: --notes needs a text" >&2
                exit 2
            fi
            CUSTOM_NOTES="$2"
            shift 2
            ;;
        *)
            echo "error: unknown argument '$1'" >&2
            exit 2
            ;;
    esac
done

TAG="v$VERSION"
ZIP="KeebLock-$VERSION.zip"

# --- Sanity ------------------------------------------------------------------
if [ -n "$(git status --porcelain)" ]; then
    echo "error: working tree is dirty. commit or stash first." >&2
    exit 1
fi
BRANCH="$(git rev-parse --abbrev-ref HEAD)"
if [ "$BRANCH" != "main" ]; then
    echo "error: not on main (you're on $BRANCH)" >&2
    exit 1
fi
# Pushing the tag alone would publish commits that main on Forgejo lacks.
git fetch --quiet origin main
if [ "$(git rev-parse HEAD)" != "$(git rev-parse FETCH_HEAD)" ]; then
    echo "error: HEAD differs from main on origin — push or pull first" >&2
    exit 1
fi
if git rev-parse "$TAG" >/dev/null 2>&1; then
    echo "error: tag $TAG already exists locally — pick a different version" >&2
    exit 1
fi
if ! command -v tea >/dev/null 2>&1; then
    echo "error: tea (forgejo/gitea cli) not found — install it first" >&2
    exit 1
fi

# --- Resolve repo, host, and publishing login from the real remote -----------
# Tracked source carries no hardcoded org/host: derive owner/repo and host from
# origin so this works for any fork and never leaks the internal URL into
# committed source or into public (mirrored) release notes.
OWNER_REPO="$(git remote get-url origin | sed -E 's#\.git$##; s#.*[:/]([^/]+/[^/]+)$#\1#')"
REMOTE_HOST="$(git remote get-url origin | sed -E 's#^[a-z]+://##; s#^[^@/]*@##; s#[:/].*##')"
if [ -z "$OWNER_REPO" ] || [ -z "$REMOTE_HOST" ]; then
    echo "error: could not derive owner/repo + host from 'git remote get-url origin'" >&2
    exit 1
fi
# A release is a deliberate, public-facing action — pin the authoring identity
# explicitly instead of inheriting tea's global default silently (the default
# can be a bot account used for automation). Override with RELEASE_LOGIN=<name>.
RELEASE_LOGIN="${RELEASE_LOGIN:-$(tea login default 2>/dev/null | awk -F': ' '/Default Login/ {print $2}' || true)}"
if [ -z "$RELEASE_LOGIN" ]; then
    echo "error: no tea login resolved — set one (tea login default <name>) or pass RELEASE_LOGIN=<name>" >&2
    exit 1
fi
RELEASE_USER="$(tea logins list 2>/dev/null | awk -v l="$RELEASE_LOGIN" -F'│' '{gsub(/ /,"",$2); gsub(/ /,"",$5)} $2 == l {print $5}' || true)"
if [ -z "$RELEASE_USER" ]; then
    echo "error: tea has no login named '$RELEASE_LOGIN' (see: tea logins list)" >&2
    exit 1
fi
echo "==> Release target: $OWNER_REPO on $REMOTE_HOST"
echo "    authoring as tea login '$RELEASE_LOGIN' (user $RELEASE_USER) — override with RELEASE_LOGIN=<name>"

# --- Build Release with version pinned ---------------------------------------
# Build BEFORE tagging: the version is pinned via the VERSION env var, not the
# tag, so the tag is not needed to build. Tagging only after a green build
# avoids leaving a pushed tag behind on a build failure — which would then
# trip the "tag already exists" guard above on the retry and force a manual
# `git push origin :refs/tags/$TAG` cleanup.
echo "==> Building Release $VERSION"
VERSION="$VERSION" scripts/build.sh release

APP="build/DerivedData/Build/Products/Release/KeebLock.app"
if [ ! -d "$APP" ]; then
    echo "error: build did not produce $APP" >&2
    exit 1
fi

# --- License-compliance guard ------------------------------------------------
# CREDITS.md carries the attribution required by the share-alike codeword
# images; it lands in the bundle only implicitly via Xcode's synchronized-
# folder resource copy (it appears nowhere in pbxproj). A future membership
# exception, rename, or ignore rule could silently drop it — fail the release
# instead of shipping an unlicensed redistribution.
if [ ! -s "$APP/Contents/Resources/CREDITS.md" ]; then
    echo "error: CREDITS.md missing or empty in $APP/Contents/Resources" >&2
    echo "       The codeword-image attribution file must ship in the bundle" >&2
    echo "       (license requirement for the share-alike images). Check that" >&2
    echo "       KeebLock/Resources/CodewordImages/CREDITS.md exists and is" >&2
    echo "       still picked up by the resource copy, then rebuild." >&2
    exit 1
fi

# Reading the signature below does not check it; this does.
codesign --verify --deep --strict "$APP" || {
    echo "error: $APP has no valid signature" >&2
    exit 1
}

# --- Package -----------------------------------------------------------------
echo "==> Packaging $ZIP"
rm -f "$ZIP"
# `ditto -c -k --keepParent` preserves macOS metadata + extended attributes;
# downloaders extracting via Finder/`unzip` get a working signed bundle.
ditto -c -k --keepParent "$APP" "$ZIP" || {
    echo "error: ditto failed to package $ZIP" >&2
    exit 1
}
SHA="$(shasum -a 256 "$ZIP" | awk '{print $1}')"
SIZE_KB="$(du -k "$ZIP" | awk '{print $1}')"

echo "    file:  $ZIP"
echo "    size:  ${SIZE_KB} KB"
echo "    sha:   $SHA"

# --- Code-signature identity -------------------------------------------------
# The (Team ID, CDHash) pair pinned to this build is the actual fake-proof
# anchor — `shasum` of the zip catches transit corruption, but only the OS-
# verified codesign identity proves the binary was produced with bmmmm's
# Apple cert. Both values get embedded in the release notes so users can
# compare them with what `codesign -dv` reports against their installed copy.
if ! CS_OUT="$(codesign -dv --verbose=4 "$APP" 2>&1)"; then
    echo "error: codesign failed on $APP" >&2
    printf '%s\n' "$CS_OUT" | sed 's/^/         /' >&2
    exit 1
fi
TEAM_ID="$(printf '%s\n' "$CS_OUT" | awk -F= '/^TeamIdentifier=/ {print $2}')"
CD_HASH="$(printf '%s\n' "$CS_OUT" | awk -F= '/^CDHash=/ {print $2}')"
# An ad-hoc signature yields the literal "not set" as its team.
if [ -z "$TEAM_ID" ] || [ "$TEAM_ID" = "not set" ] || [ -z "$CD_HASH" ]; then
    echo "error: codesign did not yield TeamIdentifier and/or CDHash for $APP" >&2
    echo "       output was:" >&2
    printf '%s\n' "$CS_OUT" | sed 's/^/         /' >&2
    exit 1
fi
echo "    team:  $TEAM_ID"
echo "    cdh:   $CD_HASH"

AUTHENTICITY_BLOCK="$(cat <<EOF
### Authenticity

This release is signed with bmmmm's Apple Personal Team. To confirm your copy
is genuine (not a re-host), run:

\`\`\`
codesign -dv --verbose=4 /Applications/KeebLock.app 2>&1 | grep -E '^(TeamIdentifier|CDHash)='
\`\`\`

Expected output for **$TAG**:

\`\`\`
TeamIdentifier=$TEAM_ID
CDHash=$CD_HASH
\`\`\`

\`TeamIdentifier\` is constant across every official KeebLock release —
forging it requires bmmmm's Apple signing cert. \`CDHash\` is unique to this
build. Both values are also surfaced in the launcher footer of the app itself
for an in-GUI side-by-side check.
EOF
)"

# --- Release notes -----------------------------------------------------------
if [ -n "$CUSTOM_NOTES" ]; then
    NOTES="$CUSTOM_NOTES

$AUTHENTICITY_BLOCK"
else
    NOTES="$(cat <<EOF
**KeebLock $VERSION** — locks the keyboard while you clean it.

### Install

Requires macOS 26 or newer on a Mac with Apple Silicon (M1 or newer).
Intel Macs are not supported.

1. Download \`$ZIP\` and unzip — you get \`KeebLock.app\`.
2. Move \`KeebLock.app\` into \`/Applications\`.
3. The app is signed with a Personal Team certificate (no Apple Developer
   ID Notarisation), so Gatekeeper will refuse to launch it on first try.
   To clear the quarantine flag once:

       xattr -dr com.apple.quarantine /Applications/KeebLock.app

   Then right-click → **Open** → **Open** to confirm. After that the app
   launches normally.
4. Grant Accessibility permission when KeebLock asks (System Settings →
   Privacy & Security → Accessibility; newer macOS versions call it
   "System & App Protection Override"). If macOS then asks which apps
   KeebLock may control, pick the button that bypasses the system
   protections, not the highlighted **Apps**: the lock has to catch keys
   system-wide.

### Verify download

\`\`\`
shasum -a 256 $ZIP
# $SHA  $ZIP
\`\`\`

$AUTHENTICITY_BLOCK

### Source

- https://github.com/bmmmm/KeebLock
EOF
)"
fi

ZIP_ABS="$(pwd)/$ZIP"
NOTES_FILE="$(pwd)/build/release-notes-$VERSION.md"
printf '%s\n' "$NOTES" > "$NOTES_FILE"

# --- Tag + push (only after every local check passed) ------------------------
echo "==> Tagging $TAG"
git tag -a "$TAG" -m "Release $VERSION"
git push origin "$TAG" || {
    git tag -d "$TAG"
    echo "error: push of $TAG failed; removed local tag — safe to retry" >&2
    exit 1
}

# From here on $TAG is public on Forgejo with no release attached yet. A
# plain re-run won't work — the "tag already exists locally" guard above
# blocks it — so a failure below needs explicit recovery guidance.
print_post_tag_recovery_hint() {
    echo "       Tag $TAG is already pushed to Forgejo with no release published yet." >&2
    echo "       Fix the issue above, then either:" >&2
    echo "         a) unwind and start over:" >&2
    echo "              git push origin :refs/tags/$TAG && git tag -d $TAG" >&2
    echo "            and re-run: scripts/release.sh $VERSION" >&2
    echo "         b) or publish by hand:" >&2
    echo "              (cd \"\$HOME\" && tea releases create \"$TAG\" --repo \"$OWNER_REPO\" --login \"$RELEASE_LOGIN\" --title \"KeebLock $VERSION\" --note \"\$(cat \"$NOTES_FILE\")\")" >&2
    echo "              (cd \"\$HOME\" && tea releases assets create \"$TAG\" \"$ZIP_ABS\" --repo \"$OWNER_REPO\" --login \"$RELEASE_LOGIN\")" >&2
}

# --- Publish via Forgejo CLI -------------------------------------------------
# Use `tea` rather than `fj` because (a) tea's auth picks up the API URL
# correctly while fj derives it from the SSH remote and lands on port 2222
# for HTTPS, and (b) tea must run from outside the repo when the repo's
# .git/config has the worktree extension enabled (Claude agent worktrees
# trigger "core.repositoryformatversion does not support extension:
# worktreeconfig"). We invoke tea from $HOME with --repo.
echo "==> Publishing release on Forgejo"
( cd "$HOME" && tea releases create "$TAG" \
      --repo "$OWNER_REPO" \
      --login "$RELEASE_LOGIN" \
      --title "KeebLock $VERSION" \
      --note "$NOTES" ) || {
    echo "error: tea failed to create release $TAG" >&2
    echo "       It may exist anyway (e.g. after a timeout). Check BEFORE deleting the tag:" >&2
    echo "         https://$REMOTE_HOST/$OWNER_REPO/releases" >&2
    echo "       If it is there, only $ZIP is missing — upload it:" >&2
    echo "         (cd \"\$HOME\" && tea releases assets create \"$TAG\" \"$ZIP_ABS\" --repo \"$OWNER_REPO\" --login \"$RELEASE_LOGIN\")" >&2
    echo "       If it is not, continue here:" >&2
    print_post_tag_recovery_hint
    exit 1
}
( cd "$HOME" && tea releases assets create "$TAG" "$ZIP_ABS" \
      --repo "$OWNER_REPO" --login "$RELEASE_LOGIN" ) || {
    echo "error: release $TAG was created but the asset upload failed." >&2
    echo "       The release is published WITHOUT $ZIP — fix it before publishing on GitHub." >&2
    echo "       Retry only the upload:" >&2
    echo "         (cd \"\$HOME\" && tea releases assets create \"$TAG\" \"$ZIP_ABS\" --repo \"$OWNER_REPO\" --login \"$RELEASE_LOGIN\")" >&2
    echo "       Or delete the release + tag and start over:" >&2
    echo "         (cd \"\$HOME\" && tea releases delete \"$TAG\" --repo \"$OWNER_REPO\" --login \"$RELEASE_LOGIN\")" >&2
    echo "         git push origin :refs/tags/$TAG && git tag -d $TAG" >&2
    exit 1
}

echo
echo "==> Done."
echo "    Forgejo: https://$REMOTE_HOST/$OWNER_REPO/releases/tag/$TAG"
echo "    GitHub is not updated yet. To publish the same release there:"
echo "      git push github main $TAG"
echo "      gh release create $TAG \"$ZIP_ABS\" --repo bmmmm/KeebLock --verify-tag \\"
echo "        --title \"KeebLock $VERSION\" --notes-file \"$NOTES_FILE\""
