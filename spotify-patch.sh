#!/bin/bash
#
# spotify-patch.sh
#
# One pass that applies both known fixes to Spotify for macOS 1.2.37.701
# (Intel / macOS 10.15). Both live in the UI archive and are independent of each
# other, so they are applied together, backed up together, and verified together.
#
# ---------------------------------------------------------------------------
# FIX 1 - search page (Contents/Resources/Apps/xpui.spa :: xpui-routes-search.js)
#
# Three separate faults, found in this order:
#
#   a) Persisted query. The search page asks Pathfinder for a *persisted* GraphQL
#      query by SHA-256. 1.2.37 ships 7a60179c... for "searchDesktop", which the
#      server no longer resolves; it answers 412 with an empty body and the
#      client's request layer only recovers from 405 or a PersistedQueryNotFound
#      error inside a 200. It surfaced as "Something went wrong. Try reloading
#      the page". Repointed at the hash 1.3.11 ships (eef7cc54...).
#
#   b) Variables. With the new hash the server demands $searchTerm; 1.2.37 sends
#      it as `query`, yielding 400 "missing variable `$searchTerm`" and a blank
#      results area. searchTerm is restored, and the flags the newer document
#      accepts are added (sectionFilters ["GENERIC"], includeAuthors,
#      includeAlbumPreReleases, includeEpisodeContentRatingsV2, isPrefix).
#
#   c) Two client-side crashes on the newer payload:
#        "Unhandled discriminated union member: SearchSectionEntity" - the
#        top-results mapper's default branch hands unknown types to an
#        assert-never logger. It now returns null, so those are skipped.
#        "TypeError: undefined is not iterable" - the search-chip reduce does
#        `const[n,i]=ae[a.typeName]` and destructures undefined for a chip type
#        1.2.37 has never seen. The lookup now falls back to [].
#
# ---------------------------------------------------------------------------
# FIX 2 - "Your operating system is out of date" modal (xpui.spa :: xpui.js)
#
# The dialog is not drawn from anything shipped in the app. It is a Quicksilver
# in-app message rendered into a sandboxed iframe, so the copy arrives from the
# server. A launch shows the chain:
#
#   quicksilver/v2/triggers?...&ctv_type=web-modal
#     -> {"type":"CLIENT_EVENT","pattern":"app:deprecation:start","format":"web-modal"}
#   quicksilver/v2/messages?...&trigger=app%3Adeprecation%3Astart
#   quicksilver/v1/track?...&templ_id=134802&trig=app%3Adeprecation...
#   quicksilver.scdn.co/js/WebModalV1.0.0.js
#
# The decision is local. In xpui.js the app-start handler requests that message
# only when the session's server-supplied product state says the client is
# deprecated:
#
#   o.session.productState?.["client-deprecated"] &&
#     dM.requestMessage({appUri:"spotify:home",trigger:oM})...
#
# That condition becomes a constant false. Messaging still initialises and every
# other trigger still works (app:start, context:start, URI triggers, jammable);
# the client simply never asks for the deprecation modal.
#
# --all-messaging additionally flips the enableInAppMessaging feature-flag
# default to false, disabling Quicksilver messages wholesale. Opt-in fallback;
# it turns off other in-app messages too.
#
# ---------------------------------------------------------------------------
# Only Contents/Resources/Apps/xpui.spa is touched, and inside it only those two
# files; every other archive entry is rewritten byte-identically. Never touches
# the binary, frameworks or the Widevine component. The original archive is kept
# where it is, renamed in place to xpui.spa.orig-<timestamp> alongside it, and
# every edit is detected on re-run (so this is safe to run whether or not the
# earlier single-purpose scripts were used). The result is re-parsed and re-read
# before it replaces the working archive.
#
# Usage:
#   ./spotify-patch.sh                        # patch /Applications/Spotify.app
#   ./spotify-patch.sh /path/to/Spotify.app   # patch that bundle instead
#   ./spotify-patch.sh --all-messaging        # also disable in-app messaging
#   ./spotify-patch.sh --restore              # newest in-place backup that differs
#   ./spotify-patch.sh --restore <bundle>     # same, for a specific bundle
#   ./spotify-patch.sh --restore <backup.spa> # restore a specific archive
#
# The bundle can also be set with SPOTIFY_APP=/path/to/Spotify.app.
# Needs only /bin/bash, a python (2.7 or 3) and standard macOS tools.

set -euo pipefail

DEFAULT_APP="/Applications/Spotify.app"
# In-place backups: the original archive is renamed next to itself.
BK_PREFIX="xpui.spa.orig-"

say() { printf '%s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

MODE="standard"
ARGS=()
for a in "$@"; do
  case "$a" in
    --all-messaging) MODE="aggressive" ;;
    *) ARGS+=("$a") ;;
  esac
done
set -- ${ARGS[@]+"${ARGS[@]}"}

# ---------------------------------------------------------------- restore mode
if [ "${1:-}" = "--restore" ]; then
  APP="${SPOTIFY_APP:-$DEFAULT_APP}"
  SRC=""
  AUTO=0
  if [ -n "${2:-}" ]; then
    if [ -d "${2}" ]; then
      APP="${2}"
      SRC="${3:-}"
    else
      SRC="${2}"
    fi
  fi
  [ -d "$APP" ] || die "Spotify not found at $APP (set SPOTIFY_APP=... or pass the bundle path)"
  SPA="$APP/Contents/Resources/Apps/xpui.spa"
  SPA_DIR="$(dirname "$SPA")"
  if [ -z "$SRC" ]; then
    AUTO=1
    # Walk strictly backwards so repeated --restore undoes successive patches
    # instead of flipping between two states. Ordering is by the timestamp in the
    # name, not by mtime: a restored archive keeps the backup's own mtime (cp -p),
    # so mtime order lies after the first restore. Two kinds of entry are skipped:
    # the .used marker file itself, and any backup that already has one.
    #
    # Collected with a glob rather than `ls` output, because a path containing
    # spaces would be split into several words by the shell if it came from a
    # command substitution.
    BKS=()
    for f in "$SPA_DIR"/"$BK_PREFIX"*; do
      if [ ! -e "$f" ]; then continue; fi
      case "$f" in *.used) continue ;; esac
      if [ -f "$f.used" ]; then continue; fi
      BKS+=("$f")
    done
    n=${#BKS[@]}
    while [ "$n" -gt 0 ]; do
      n=$((n - 1))
      cand="${BKS[$n]}"
      if ! cmp -s "$cand" "$SPA"; then
        SRC="$cand"
        break
      fi
    done
    [ -n "$SRC" ] || die "no older in-place backup left to restore; nothing to do"
  fi
  [ -f "$SRC" ] || die "backup not found: $SRC"
  say "restoring: $SRC"
  say "     into: $SPA"
  cp -p "$SRC" "$SPA"
  say "done. relaunch Spotify."
  if [ "$AUTO" -eq 1 ]; then : > "$SRC.used"; fi
  exit 0
fi

APP="${1:-${SPOTIFY_APP:-$DEFAULT_APP}}"
[ -d "$APP" ] || die "no app bundle at $APP (pass the path, e.g. ./spotify-patch.sh /Applications/Spotify.app)"
SPA="$APP/Contents/Resources/Apps/xpui.spa"
[ -f "$SPA" ] || die "no UI archive at $SPA"

if command -v pgrep >/dev/null 2>&1 && pgrep -x Spotify >/dev/null 2>&1; then
  die "Spotify is running. Quit it first (the archive is replaced on disk while it is closed)."
fi

VERSION="$(/usr/bin/defaults read "$APP/Contents/Info.plist" CFBundleShortVersionString 2>/dev/null || true)"

say "app:     $APP"
say "version: ${VERSION:-unknown}"
say "archive: $SPA"
say "mode:    $MODE"
say ""

SPA_DIR="$(dirname "$SPA")"
STAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP="$SPA_DIR/$BK_PREFIX$STAMP"
# Two runs inside one second would collide; keep the older one intact.
while [ -e "$BACKUP" ]; do BACKUP="$BACKUP.b"; done

PY=""
for c in /usr/bin/python3 /usr/local/bin/python3 /usr/bin/python; do
  [ -x "$c" ] && PY="$c" && break
done
[ -n "$PY" ] || die "no python found (needed only to rewrite two files inside the zip)"

if ! "$PY" - "$SPA" "$BACKUP" "$MODE" <<'PYEOF'
import os, shutil, sys, zipfile

spa, backup_path, mode = sys.argv[1], sys.argv[2], sys.argv[3]

SEARCH = "xpui-routes-search.js"
UI = "xpui.js"

# ---- fix 1: the search page
OLD_HASH = b"7a60179c5d6b6c385e849438efb1398392ef159d82f2ad7158be5e80bf7817a9"
NEW_HASH = b"eef7cc54888d91bdd6802623477873caa3948ae173a0c34fd86827b267e94c03"

OLD_VARS = (
    b'{searchTerm:e,offset:s,limit:r,numberOfTopResults:a,includeAudiobooks:t,'
    b'includeArtistHasConcertsField:n,includePreReleases:i,includeLocalConcertsField:o}'
)
# What version 1 of the search fix wrote; kept so such an archive can be corrected.
V1_VARS = (
    b'{query:e,offset:s,limit:r,numberOfTopResults:a,includeAudiobooks:t,'
    b'includeArtistHasConcertsField:n,includePreReleases:i,includeLocalConcertsField:o,'
    b'includeAuthors:!1,includeAlbumPreReleases:!1,includeEpisodeContentRatingsV2:!0,'
    b'isPrefix:!1,sectionFilters:["GENERIC"]}'
)
NEW_VARS = (
    b'{searchTerm:e,offset:s,limit:r,numberOfTopResults:a,includeAudiobooks:t,'
    b'includeArtistHasConcertsField:n,includePreReleases:i,includeLocalConcertsField:o,'
    b'includeAuthors:!1,includeAlbumPreReleases:!1,includeEpisodeContentRatingsV2:!0,'
    b'isPrefix:!1,sectionFilters:["GENERIC"]}'
)

# Per-guard markers (v3a/v3b/v3c): the three mapper defaults are identical once
# patched, so a shared marker would make guards 2 and 3 look already applied.
GUARDS = [
    (b'default:return(0,h.k)(e),null', b'default:return null/*v3a*/',
     "unknown entity type in one mapper no longer throws"),
    (b'default:return(0,h.k)(s),null', b'default:return null/*v3b*/',
     "unknown entity type in a second mapper no longer throws"),
    (b'default:return(0,h.k)(r),null', b'default:return null/*v3c*/',
     "SearchSectionEntity in top results no longer throws"),
    (b'const[n,i]=ae[a.typeName]', b'const[n,i]=ae[a.typeName]||[]',
     "unknown search chip type no longer throws"),
]

# ---- fix 2: the deprecation modal
DEP_OLD = (
    b'o.session.productState?.["client-deprecated"]&&'
    b'dM.requestMessage({appUri:"spotify:home",trigger:oM})'
)
DEP_NEW = b'!1&&dM.requestMessage({appUri:"spotify:home",trigger:oM})'

MSG_OLD = (
    b'{name:"enableInAppMessaging",'
    b'description:"Enables quicksilver in-app messaging modal",default:!0}'
)
MSG_NEW = (
    b'{name:"enableInAppMessaging",'
    b'description:"Enables quicksilver in-app messaging modal",default:!1}'
)


def fail(msg):
    sys.stderr.write("error: %s\n" % msg)
    sys.exit(1)


class Target(object):
    """One file inside the archive, with its own edits and change log."""

    def __init__(self, name, data):
        self.name = name
        self.orig = data
        self.text = data
        self.changes = []
        self.applied = []

    def sub(self, old, new, label, required=True):
        # Already-applied is checked FIRST: the chip guard's original text is a
        # substring of its guarded form, so testing the original first would
        # append a second ||[] on every re-run.
        if new in self.text:
            return False
        if old in self.text:
            if self.text.count(old) != 1:
                fail("%s: %s: expected exactly one occurrence of the original "
                     "text, found %d" % (self.name, label, self.text.count(old)))
            self.text = self.text.replace(old, new)
            self.applied.append((old, new))
            self.changes.append(label)
            return True
        if required:
            fail("%s: %s: the expected original text was not found, so this "
                 "archive differs from the 1.2.37 layout" % (self.name, label))
        return False

    def check_brackets(self):
        for tok in (b"{", b"}", b"(", b")", b"[", b"]"):
            expected = self.orig.count(tok)
            for old, new in self.applied:
                expected += new.count(tok) - old.count(tok)
            if self.text.count(tok) != expected:
                fail("%s: %r appears %d times, expected %d; aborting before "
                     "writing" % (self.name, tok, self.text.count(tok), expected))


try:
    zin = zipfile.ZipFile(spa, "r")
except Exception:
    fail("%s is not a readable zip archive" % spa)

names = zin.namelist()
for required_name in (SEARCH, UI):
    if required_name not in names:
        fail("%s not found in the archive - this is not the 1.2.x UI layout"
             % required_name)

search = Target(SEARCH, zin.read(SEARCH))
ui = Target(UI, zin.read(UI))

# ---- fix 1 -----------------------------------------------------------------
# hash
if OLD_HASH in search.text:
    search.sub(OLD_HASH, NEW_HASH, "searchDesktop persisted-query hash")
elif NEW_HASH not in search.text:
    fail("the 1.2.37 searchDesktop hash is missing and the 1.3.11 hash is absent too")

# variables: pristine, or the wrong rename from an earlier version
if not search.sub(OLD_VARS, NEW_VARS, "search variables", required=False):
    search.sub(V1_VARS, NEW_VARS, "search variables (corrected)", required=False)

# crash guards
for old, new, label in GUARDS:
    search.sub(old, new, label)

# ---- fix 2 -----------------------------------------------------------------
ui.sub(DEP_OLD, DEP_NEW, "deprecation modal is no longer requested on app start")
if mode == "aggressive":
    ui.sub(MSG_OLD, MSG_NEW, "in-app messaging (Quicksilver) disabled via feature flag")

targets = {SEARCH: search, UI: ui}
changes = search.changes + ui.changes

if not changes:
    zin.close()
    fail("already patched and up to date; nothing to do")

for t in (search, ui):
    t.check_brackets()

tmp = spa + ".patched"
if os.path.exists(tmp):
    os.remove(tmp)

zout = zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED)
try:
    for item in zin.infolist():
        t = targets.get(item.filename)
        payload = t.text if t is not None else zin.read(item.filename)
        zout.writestr(item, payload)
finally:
    zout.close()
    zin.close()

# Verify the rewritten archive before it replaces the working one.
chk = zipfile.ZipFile(tmp, "r")
if chk.testzip() is not None:
    chk.close()
    os.remove(tmp)
    fail("rewritten archive is corrupt; original left untouched")
back_search = chk.read(SEARCH)
back_ui = chk.read(UI)
chk.close()

problems = []
if NEW_HASH not in back_search:
    problems.append("the new search hash is not in the file")
if OLD_HASH in back_search:
    problems.append("the old search hash is still in the file")
if NEW_VARS not in back_search or V1_VARS in back_search:
    problems.append("the search variables were not written correctly")
for mark in (b"/*v3a*/", b"/*v3b*/", b"/*v3c*/"):
    if back_search.count(mark) != 1:
        problems.append("%s appears %d times, expected once"
                        % (mark, back_search.count(mark)))
if b"const[n,i]=ae[a.typeName]||[]" not in back_search:
    problems.append("the search chip guard is missing")
if b"||[]||[]" in back_search:
    problems.append("a search guard was applied twice")
if DEP_NEW not in back_ui:
    problems.append("the deprecation-modal condition was not written")
if DEP_OLD in back_ui:
    problems.append("the original deprecation-modal condition is still present")
if mode == "aggressive":
    if MSG_NEW not in back_ui:
        problems.append("the messaging flag was not flipped")
    if MSG_OLD in back_ui:
        problems.append("the old messaging flag default is still present")
if problems:
    os.remove(tmp)
    fail("verification failed (%s); original left untouched" % "; ".join(problems))

try:
    shutil.copy2(spa, backup_path)
except Exception:
    os.remove(tmp)
    fail("could not write the backup to %s; original left untouched" % backup_path)

try:
    os.replace(tmp, spa)
except AttributeError:  # python 2.7
    os.remove(spa)
    shutil.move(tmp, spa)

for c in changes:
    sys.stdout.write("  changed: %s\n" % c)
sys.stdout.write("rewrote %s and %s inside the archive\n" % (SEARCH, UI))
PYEOF
then
  exit 1
fi
say "backup:  $BACKUP"

# Modifying Resources invalidates Spotify's signature. Re-seal ad-hoc so macOS
# does not treat the bundle as damaged. Harmless if it fails.
if [ "$(uname -s)" = "Darwin" ] && command -v codesign >/dev/null 2>&1; then
  say ""
  say "re-signing the bundle (ad-hoc) ..."
  if codesign --force --deep -s - "$APP" 2>/dev/null; then
    say "re-signed."
  else
    say "warning: codesign failed; Spotify will probably still launch."
  fi
fi

say ""
say "sha256 of patched archive:"
shasum -a 256 "$SPA" 2>/dev/null || true
say ""
say "Next:"
say "  1. Launch Spotify. Search should return results."
say "  2. The out-of-date modal should not appear at all."
say ""
say "The original archive is still in the bundle, renamed:"
say "  $BACKUP"
say "To undo: ./spotify-patch.sh --restore"
