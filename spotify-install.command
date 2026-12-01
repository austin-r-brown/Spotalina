#!/bin/bash
#
# spotify-install.command
#
# Double-click this in Finder. macOS runs .command files in Terminal (a plain
# .sh would open in a text editor instead), which is what gives the script a
# window to print into and a prompt you can answer.
#
# It is self-contained on purpose: clone or unzip this folder and double-click.
# It needs only this file and the patch beside it:
#
#     1. this file                                  (spotify-install.command)
#     2. the patch                                  (spotify-patch.sh)
#
# The Spotify 1.2.37.701 archive (e.g. Spotify.tbz) is used if one is already in
# this folder or in ~/Downloads; otherwise it is downloaded (see ARCHIVE_URL).
#
# What it does: unpacks the .tbz into a temporary staging directory, finds the
# "Contents" folder inside it (at the top level, or nested in Spotify/ or
# Spotify.app/), assembles /Applications/Spotify.app from it, clears the
# quarantine flag, reports the version and architecture, and then asks whether to
# run the patch against the bundle it just built.
#
# The archive is never modified. An existing /Applications/Spotify.app is moved
# aside to Spotify.app.bak-<timestamp> rather than deleted, and the path is
# printed so it can be put back.
#
# If no archive is present it offers to download the 1.2.37.701 Intel build
# (about 130 MB) from ARCHIVE_URL below and saves it beside this file, so the
# archive never has to live in version control.
#
# Usage:
#   double-click                                  # newest archive beside this file, else ~/Downloads
#   ./spotify-install.command ~/Downloads/x.tbz   # a specific archive
#   ./spotify-install.command --no-patch          # assemble only, skip the prompt
#   ./spotify-install.command --dest /Applications
#
# Quit Spotify first: replacing a running bundle leaves a half-moved app.

set -eu

DEST="/Applications"
RUN_PATCH=1
ARCHIVE=""
DIR="$(cd "$(dirname "$0")" && pwd)"

# Where the 1.2.37.701 Intel archive comes from when it is not on disk. It is
# ~130 MB, so it is deliberately not committed to the repo; the installer offers
# to fetch it instead of failing, and writes it next to itself.
ARCHIVE_URL="https://loadspot.amd64fox1.workers.dev/download/spotify-autoupdate-1.2.37.701.ge66eb7bc-x86_64.tbz"

say() { printf '%s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }
warn() { printf 'warning: %s\n' "$*" >&2; }

# One pass over the arguments. --dest consumes the next word, so no value can
# leak through as a positional.
i=1
while [ "$i" -le "$#" ]; do
  a="${!i}"
  case "$a" in
    --help|-h)
      # Print the header comment only: stop at the first non-comment line, so
      # editing the header never needs the line range kept in sync by hand.
      help_end=$(awk 'NR > 1 && $0 !~ /^#/ { print NR - 1; exit }' "$0")
      sed -n "2,${help_end}p" "$0" | sed 's/^# \{0,1\}//'
      exit 0 ;;
    --no-patch)
      RUN_PATCH=0 ;;
    --dest)
      j=$((i + 1))
      [ "$j" -le "$#" ] || die "--dest needs a directory"
      DEST="${!j}"
      i=$((i + 1)) ;;
    -*)
      die "unknown option: $a" ;;
    *)
      if [ -z "$ARCHIVE" ]; then
        ARCHIVE="$a"
      else
        die "unexpected extra argument: $a"
      fi ;;
  esac
  i=$((i + 1))
done

# ------------------------------------------------------------ find the archive
# Newest archive in a directory, found without parsing ls output: parsing it
# splits names containing spaces into several words. A plain glob never splits,
# and mtime decides the winner.
STAT_MTIME="stat -f %m"
if stat -c %Y / >/dev/null 2>&1; then STAT_MTIME="stat -c %Y"; fi

newest_archive() {
  best=""
  best_t=-1
  for f in "$1"/*.tbz "$1"/*.tar.bz2 "$1"/*.tbz2; do
    if [ ! -f "$f" ]; then continue; fi
    t=$($STAT_MTIME "$f" 2>/dev/null || echo 0)
    case "$t" in ''|*[!0-9]*) t=0 ;; esac
    if [ "$t" -gt "$best_t" ]; then best_t="$t"; best="$f"; fi
  done
  if [ -n "$best" ]; then printf '%s\n' "$best"; fi
}

if [ -z "$ARCHIVE" ]; then
  # The three-file workflow keeps the archive beside this script, so look there
  # first; ~/Downloads is the fallback for a freshly downloaded one.
  for search_dir in "$DIR" "$HOME/Downloads"; do
    ARCHIVE="$(newest_archive "$search_dir")"
    if [ -n "$ARCHIVE" ]; then break; fi
  done
  if [ -z "$ARCHIVE" ]; then
    say "no archive found in $DIR or ~/Downloads."
    say "it can be downloaded (about 130 MB):"
    say "  $ARCHIVE_URL"
    printf 'Download it now? [Y/n] '
    answer=""
    if ! { read -r answer </dev/tty; } 2>/dev/null; then
      read -r answer 2>/dev/null || answer=""
    fi
    case "$answer" in
      n|N|no|No|NO)
        die "no archive to install. Put the .tbz beside this file, or pass its path." ;;
    esac
    command -v curl >/dev/null 2>&1 || die "curl not found; download the archive yourself and pass its path"
    TARGET="$DIR/Spotify 1.2.37.701.tbz"
    say ""
    say "downloading to: $TARGET"
    # Written to .part first so a failed transfer is never picked up as an
    # archive by the next run.
    if ! curl -fL --progress-bar -o "$TARGET.part" "$ARCHIVE_URL"; then
      rm -f "$TARGET.part"
      die "download failed: $ARCHIVE_URL"
    fi
    mv "$TARGET.part" "$TARGET" || die "could not finish writing $TARGET"
    ARCHIVE="$TARGET"
  fi
  say "using newest archive: $ARCHIVE"
fi

[ -f "$ARCHIVE" ] || die "archive not found: $ARCHIVE"

# ---------------------------------------------------------------- unpack
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/spotify-install.XXXXXX")" || die "could not create a staging directory"
cleanup() { rm -rf "$STAGE"; }
trap cleanup EXIT INT TERM

say ""
say "unpacking: $ARCHIVE"
if ! tar -xjf "$ARCHIVE" -C "$STAGE" 2>/dev/null; then
  # Some archives are tar.bz2 with a different suffix, or gzipped.
  if ! tar -xf "$ARCHIVE" -C "$STAGE" 2>/dev/null; then
    die "could not unpack $ARCHIVE (expected a bzip2 tar archive)"
  fi
fi

# ------------------------------------------------------------ locate Contents
CONTENTS=""
if [ -f "$STAGE/Contents/Info.plist" ]; then
  CONTENTS="$STAGE/Contents"
else
  CONTENTS="$(find "$STAGE" -maxdepth 4 -type d -name Contents 2>/dev/null | head -1)"
  if [ -n "$CONTENTS" ] && [ ! -f "$CONTENTS/Info.plist" ]; then
    CONTENTS=""
  fi
fi
[ -n "$CONTENTS" ] || die "no Contents/Info.plist found inside the archive - is this the Spotify 1.2.x build?"

BIN="$CONTENTS/MacOS/Spotify"
[ -f "$BIN" ] || die "the archive has Contents/ but no Contents/MacOS/Spotify - not a Spotify app bundle"
[ -f "$CONTENTS/Resources/Apps/xpui.spa" ] || warn "no Contents/Resources/Apps/xpui.spa in the archive; the patch will not apply"

# ------------------------------------------------------------------ install
APP="$DEST/Spotify.app"
mkdir -p "$DEST" 2>/dev/null || die "cannot create $DEST"
if [ ! -w "$DEST" ]; then
  die "$DEST is not writable by this user; install somewhere else with --dest"
fi

# Replacing the bundle underneath a running client is how you get a half-moved
# app, so refuse while it is up - same rule the patch enforces.
if command -v pgrep >/dev/null 2>&1 && pgrep -x Spotify >/dev/null 2>&1; then
  die "Spotify is running. Quit it first (the bundle is replaced on disk)."
fi

STAMP="$(date +%Y%m%d-%H%M%S)"
ASIDE=""
if [ -e "$APP" ]; then
  ASIDE="$APP.bak-$STAMP"
  say "moving the existing bundle aside: $ASIDE"
  mv "$APP" "$ASIDE" || die "could not move the existing $APP aside"
fi

say "assembling: $APP"
mkdir -p "$APP"
if command -v ditto >/dev/null 2>&1; then
  ditto "$CONTENTS" "$APP/Contents" || { rm -rf "$APP"; die "could not copy the bundle into place"; }
else
  cp -R "$CONTENTS" "$APP/Contents" || { rm -rf "$APP"; die "could not copy the bundle into place"; }
fi

chmod -R u+rwX,go+rX "$APP" 2>/dev/null || true
chmod +x "$APP/Contents/MacOS/Spotify" 2>/dev/null || true

# A downloaded archive is marked; clearing the flag stops the "damaged" dialog
# before the patch re-signs the bundle.
if command -v xattr >/dev/null 2>&1; then
  xattr -dr com.apple.quarantine "$APP" 2>/dev/null || true
  xattr -dr com.apple.quarantine "$ARCHIVE" 2>/dev/null || true
fi

# --------------------------------------------------------------- report
VERSION=""
if command -v defaults >/dev/null 2>&1; then
  VERSION="$(defaults read "$APP/Contents/Info.plist" CFBundleVersion 2>/dev/null || true)"
fi
if [ -z "$VERSION" ] && command -v python3 >/dev/null 2>&1; then
  VERSION="$(python3 - "$APP/Contents/Info.plist" <<'PY' 2>/dev/null || true
import plistlib, sys
try:
    print(plistlib.load(open(sys.argv[1], "rb")).get("CFBundleVersion", ""))
except Exception:
    pass
PY
)"
fi

ARCH=""
if command -v lipo >/dev/null 2>&1; then
  ARCH="$(lipo -archs "$BIN" 2>/dev/null || true)"
fi

say ""
say "installed: $APP"
say "version:   ${VERSION:-unknown}"
say "arch:      ${ARCH:-unknown}"

case "$VERSION" in
  1.2.37.*) : ;;
  "")       warn "could not read the bundle version; the patch expects 1.2.37.701" ;;
  *)        warn "this is not the 1.2.37.701 build the patch was written for;" \
                "its text edits will not match and it will refuse to change anything" ;;
esac
case "$ARCH" in
  *x86_64*|*i386*) : ;;
  "")              : ;;
  *)               warn "no x86_64 slice reported; a 2017 Intel MacBook needs one" ;;
esac
if [ -n "$ASIDE" ]; then
  say ""
  say "the previous bundle is at: $ASIDE"
  say "to put it back:  rm -rf \"$APP\" && mv \"$ASIDE\" \"$APP\""
fi

# ------------------------------------------------------------------- patch
PATCHER=""
for cand in "$DIR/spotify-patch.sh" "$HOME/Desktop/spotify-patch.sh" \
            "/Volumes/Other/spotify-patch.sh"; do
  if [ -f "$cand" ]; then PATCHER="$cand"; break; fi
done

say ""
if [ "$RUN_PATCH" -eq 0 ]; then
  say "skipping the patch (--no-patch)."
  if [ -n "$PATCHER" ]; then
    say "run it when ready:  \"$PATCHER\" \"$APP\""
  else
    say "spotify-patch.sh was not found in this folder, on the Desktop, or in /Volumes/Other."
  fi
  exit 0
fi

if [ -z "$PATCHER" ]; then
  say "spotify-patch.sh was not found in this folder, on the Desktop, or in /Volumes/Other,"
  say "so the patch was not run. Put it next to this file and run this again, or:"
  say "  /path/to/spotify-patch.sh \"$APP\""
  exit 0
fi

say "About to run:"
say "  \"$PATCHER\" \"$APP\""
printf 'Run the patch now? [Y/n] '
answer=""
if ! { read -r answer </dev/tty; } 2>/dev/null; then
  read -r answer 2>/dev/null || answer=""
fi
case "$answer" in
  n|N|no|No|NO)
    say ""
    say "skipped. Run it when ready:  \"$PATCHER\" \"$APP\""
    exit 0 ;;
esac

say ""
"$PATCHER" "$APP"
