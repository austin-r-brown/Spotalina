# Spotalina

Two surgical fixes for **Spotify for macOS 1.2.37.701** (Intel, macOS 10.15 Catalina)
that keep an old build usable:

1. **Search works again** — the page no longer fails with "Something went wrong. Try
   reloading the page" or an empty results area.
2. **The "Your operating system is out of date" modal is gone** — it no longer appears
   at launch.

Both fixes are plain text edits inside `xpui.spa`, the UI archive. No binaries,
frameworks or components are modified, nothing is re-signed with a different identity,
and the original archive is kept on disk so you can undo everything.

---

## Requirements

| | |
|---|---|
| Spotify | 1.2.37.701, build `1.2.37.701.ge66eb7bc-1227` |
| macOS | 10.15 Catalina or later, **Intel** (x86_64 — no Apple Silicon build) |
| Tools | `/bin/bash`, one `python` (2.7 or 3, both ship with macOS), standard macOS utilities |

The patch matches exact strings from that one build. On any other version it refuses
with "expected original text was not found" instead of mangling the bundle — so a
failed run is safe, not half-applied.

---

## Quick start

Grab this folder, double-click the installer, follow the prompts. Nothing else to
prepare: the installer downloads the 130 MB Spotify archive itself.

Get the files by cloning, or with GitHub's **Code → Download ZIP**:

```bash
git clone git@github.com:austin-r-brown/Spotalina.git
cd Spotalina
open .
```

Then:

1. **Quit Spotify.**
2. **Double-click `spotify-install.command`.** Finder runs it in Terminal.
3. Answer `y` to download the archive if asked — it saves `Spotify 1.2.37.701.tbz`
   next to the script, about 130 MB, once.
4. Answer `y` when it asks whether to run the patch.
5. Reopen Spotify.

The installer unpacks the archive to a temporary directory, finds `Contents` (top level,
or nested in `Spotify/` / `Spotify.app/`), builds `/Applications/Spotify.app`, clears
the quarantine flag, reports the version and architecture, and runs the patch against
the bundle it just built. Your existing install is moved aside, never deleted.

If double-clicking does nothing, macOS is blocking the file — ZIP downloads arrive
quarantined. Either right-click → **Open**, or run it once:

```bash
chmod +x spotify-install.command spotify-patch.sh
xattr -d com.apple.quarantine spotify-install.command 2>/dev/null
```

### If you already have the archive

Nothing to do differently — drop the `.tbz` beside `spotify-install.command`, or leave
it in `~/Downloads`, and the installer uses it instead of downloading. To point it at a
specific file:

```bash
./spotify-install.command ~/Downloads/my-spotify.tbz
```

### Already have Spotify 1.2.37.701 installed?

Skip the installer — patch the app you have:

```bash
./spotify-patch.sh
```

It still works if you already ran one of the older single-purpose scripts; every edit is
detected before it is applied, so re-running is safe.

### Where the archive comes from

The installer fetches it from:

```
https://loadspot.amd64fox1.workers.dev/download/spotify-autoupdate-1.2.37.701.ge66eb7bc-x86_64.tbz
```

You only need that URL if you want the file by hand (offline install, or slow
connection). It is 130.5 MB (136,794,893 bytes) — over GitHub's hard 100 MB per-file
limit, and not ours to redistribute — which is why the archive is fetched at install
time instead of being committed here. A failed or partial download is discarded rather
than left behind as a broken archive.

---

## What the patch actually changes

Only `Contents/Resources/Apps/xpui.spa` is touched, and inside it only two files. Every
other archive entry is rewritten byte-identically, and the result is re-parsed and
re-read before it replaces the working archive.

### Fix 1 — search (`xpui-routes-search.js`)

Three separate faults, all caused by an old client talking to a newer server:

- **Stale persisted query.** The page asks Pathfinder for a GraphQL query by SHA-256.
  1.2.37 sends a hash the server no longer resolves; it answers `412` with an empty
  body, and the client only recovers from `405` or a `PersistedQueryNotFound` error —
  hence the generic "Something went wrong" page. Repointed at the hash 1.3.11 uses.
- **Missing variables.** With the new hash the server demands `$searchTerm`, but 1.2.37
  sends it as `query` (HTTP 400, blank results). `searchTerm` is restored and the
  newer flags the document accepts are added: `sectionFilters: ["GENERIC"]`,
  `includeAuthors`, `includeAlbumPreReleases`, `includeEpisodeContentRatingsV2`,
  `isPrefix`.
- **Two client-side crashes on the newer payload.** The top-results mapper's default
  branch threw `Unhandled discriminated union member: SearchSectionEntity`, and the
  search-chip reduce destructured `undefined` (`TypeError: undefined is not iterable`).
  Unknown section types are now skipped, and the shoe lookup falls back to `[]`.

### Fix 2 — the deprecation modal (`xpui.js`)

The dialog is **not** drawn from anything shipped in the app. It is a Quicksilver
in-app message rendered into a sandboxed iframe, so its copy arrives from the server:
`WebModalV1.0.0.js`, template `134802`, trigger `app:deprecation:start`.

The *decision* to request it is local — the app-start handler asks for that message only
when the session's server-supplied product state says the client is deprecated. That
condition becomes a constant `false`. Messaging still initialises and every other
trigger (`app:start`, `context:start`, URI triggers, jammable) still works; the client
simply never requests the deprecation modal.

---

## Undo

The original archive is **not** moved or deleted. It is renamed in place, right next to
the live one:

```
/Applications/Spotify.app/Contents/Resources/Apps/xpui.spa.orig-20261201-093258
```

To go back:

```bash
./spotify-patch.sh --restore            # newest backup, /Applications
./spotify-patch.sh --restore "/path/to/My Spotify.app"
./spotify-patch.sh --restore <backup.spa>   # one specific archive
```

Each `--restore` steps back through the backups, newest first, writing a `.used` marker
so a second run does not undo the same one twice. Run it as many times as you patched.

The installer also never deletes an existing install: it renames it to
`Spotify.app.bak-<timestamp>` and prints the path, so the whole app can be put back by
renaming.

---

## Reference

### `spotify-install.command`

```
double-click                                newest .tbz beside the script, else ~/Downloads
./spotify-install.command ~/Downloads/x.tbz  a specific archive
./spotify-install.command --no-patch         assemble only, skip the prompt
./spotify-install.command --dest <dir>       install somewhere other than /Applications
```

### `spotify-patch.sh`

```
./spotify-patch.sh                          patch /Applications/Spotify.app
./spotify-patch.sh /path/to/Spotify.app     patch that bundle
./spotify-patch.sh --all-messaging          also disable in-app messaging entirely
./spotify-patch.sh --restore [target]       undo (see above)
```

`SPOTIFY_APP=/path/to/Spotify.app` sets the bundle for either mode. Both scripts refuse
to run while Spotify is open.

**Spaces in paths are fine** — archives, install destinations, bundle paths and backup
names may all contain spaces.

---

## Troubleshooting

**"expected original text was not found"**
The installed build is not `1.2.37.701.ge66eb7bc-1227`. Nothing was changed. Reinstall
the matching version, or adapt the constants in `spotify-patch.sh` to the new bundle.

**The modal came back**
Try the wider fallback, then quit and reopen Spotify:

```bash
./spotify-patch.sh --all-messaging
```

This also turns off other in-app messages. If the modal is still there, the server found
another trigger — `spotify-nag-hunt.sh --live` records a launch and writes the Quicksilver
requests to `live.txt`.

**Search still empty, or a different error**
`spotify-search-probe.sh` and `spotify-nag-probe.sh` capture the network requests; the
error text in the app plus that trace identifies which of the three search faults remains.

**Spotify asks to be repaired / won't launch**
Restore and reinstall:

```bash
./spotify-patch.sh --restore
```

### What was verified, and what was not

Verified end to end against the real 1.2.37.701 archive: a fresh archive takes all seven
edits with all 429 entries preserved and both edited files parsing under `node --check`;
re-running refuses; a partially pre-patched archive upgrades correctly; `--restore`
reproduces the pristine archive byte-for-byte; the three-file flow (install → prompt →
patch) works, including every path containing spaces.

Not verified: the macOS-specific branches (`ditto`, `xattr`, `codesign`, `lipo`,
`defaults`) were exercised on Linux substitutes. Actual launch behaviour on Catalina is
confirmed by using it.

---

## Files

Essential:

| File | Purpose |
|---|---|
| `spotify-install.command` | double-clickable, self-contained installer |
| `spotify-patch.sh` | applies both fixes, backs up, restores |
| `README.md` | this file |

Superseded — kept only for diagnosis, safe to delete (`spotify-patch.sh` covers both
fixes):

| File | Purpose |
|---|---|
| `spotify-search-patch.sh` | search fix alone |
| `spotify-nag-patch.sh` | modal fix alone |
| `spotify-search-probe.sh` | capture search network traffic |
| `spotify-nag-probe.sh` | capture launch/modals |
| `spotify-nag-hunt.sh` | full launch trace (`--live` → `live.txt`) |
| `spotify-find-os-nag.sh` | locate the deprecation modal's source |
| `spotify-search-diag.sh` | earlier search diagnostics |

`*.tbz`, `xpui.spa*` and `*.used` are ignored by git — they are large, and the backups
are yours, not source.
