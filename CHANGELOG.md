# Changelog

## [v2.7.0]

### Added

- **Sus Paths (Wait)** card backed by `sus_paths_wait.txt` for directories or
  files that may not exist yet when boot finishes. A background watcher checks
  them every 3 seconds, leaves missing paths alone, calls `add_sus_path_loop`
  once a path appears, and re-adds it if the path is deleted and recreated.
- The watcher tracks `dev:inode` fingerprints, so a quick delete+recreate
  between two polls is still detected and hidden again.
- Root app directory hiding now uses the same watcher for `Android/data` and
  `Android/obb` sandbox dirs derived from `app_hide.txt` (both `/data/media/0`
  and `/sdcard` forms). Missing dirs are no longer skipped forever.
- `--apply-sus-paths-wait [file]` and `--watch-sus-paths` CLI commands.
- New config files are seeded automatically during migration on upgrade.

### Changed

- **Root app directory hiding** is now a compact card matching every other
  config box: badge, notes, Edit, Custom File, and Apply. Clicking Edit opens
  the app selection page instead of expanding the full list inline.
- The Root app directory hiding card now has an external `.txt` import button;
  imported package names are merged into `app_hide.txt` and applied.
- Added Root App Directory Hiding (`app_hide.txt`) to the home page config
  summary tiles.
- The watcher is started by `service.sh`, stopped by `hotinstall.sh` before a
  hot update, and matched by `uninstall.sh`.

### Notes

- The watcher starts before the boot settle delay so sandbox dirs created right
  after boot are picked up.
- Unchecking an app still clears its kernel entry on the next boot; the watcher
  only manages adding/re-adding paths for the current selection.


## [v2.6.0]

### Added

- **Root app directory hiding**: a dedicated card on the SuSFS page lets you pick
  apps that already have root. For each selected package, the module checks
  `/data/media/0/Android/data/<pkg>` and `/data/media/0/Android/obb/<pkg>` and
  hides only the directories that exist through `add_sus_path_loop`, adding both
  the `/data/media/0` form and the `/sdcard` form
- Selections are stored in a separate `app_hide.txt` file, not in
  `sus_paths_loop.txt`, so the normal path lists stay untouched; the file is
  included in backups and restored by self-heal. Ticking or unticking an app
  saves it automatically (debounced atomic write)
- The card has its own **Apply** button, matching the other config boxes: it
  flushes any pending save and only runs `--apply-app-hide` for the selected
  apps in `app_hide.txt`
- The kernel toggles card was moved below this section
- Checkboxes use a custom themed style instead of the native widget
- `--apply-app-hide` CLI subcommand

### Notes

- The card only lists user-installed apps and shows `data` / `obb` badges for
  directories that currently exist
- SUSFS path hiding is global. Only select apps granted root: a normal app may
  lose access to its own external sandbox, while a root process can still read
  and write a hidden directory
- Unchecking an app is saved automatically, but the kernel flag already applied
  is cleared on the next boot


## [v2.5.0]

Snapshot metadata used to be readable only by decompressing the archive, so the
backup page paid for every field. The archive format changed to one that carries
its index at the end of the file, so a listing reads a tail, not a payload.

### Changed

- **Snapshots are `.7z`**, written by the shipped `module/bin/7zr` (aarch64,
  7-Zip 26.06, LGPL - see `bin/7zr.NOTICE`). Entries are stored non-solid
  (`-ms=off`), so restoring one file never unpacks the rest
- The reason travels as a **zero-byte entry named `META_reason=<reason>`**: it is
  part of the archive's entry index, so the page reads it from the file tail.
  Nothing is encoded into host file names and nothing sits next to the archive
- `MANIFEST` stays inside every snapshot as the authoritative copy
- The backup page reads one JSON document built by one `7zr l -slt` and one awk:
  the per-field, per-snapshot forks are gone
- Snapshots from 2.4.0 and older (`tar.gz`) are **not read back**. They stay on
  disk, `--status` counts them, `--drop-legacy-snapshots` deletes them
- If `7zr` cannot run on the device, snapshots fall back to `tar.gz` instead of
  failing; `--status` says which backend is active

### Added

- `--snapshot-doctor`: proves the archive tool writes, lists and extracts before
  anyone trusts it with a backup
- `--drop-legacy-snapshots`
- The installer reports the 7zr version it found, or that it will fall back
- `tools/test-backup-json.sh` checks the parser against a captured listing on
  every build

## [v2.4.0]

### Fixed

- **The config merge could empty a list file.** It was written for `KEY=value`
  files and applied to every file, so `sus_paths.txt`, `sus_maps.txt`,
  `kstat_paths.txt`, `open_redirect.txt` and `cmdline_or_bootconfig.txt` lost
  every line and came back with only the `#id` header. A file is now rewritten
  only when every one of its lines is a comment or a `KEY=value` pair; anything
  else is left exactly as it is. The file about to be rewritten is copied to
  `.state/config_prev/<version>/` first
- The merge has cases in `tools/test-config-merge.sh` and they run on every
  build: list file, empty file, unknown keys, values with spaces

### Changed

- **The module description is one short line again.** The live status used to be
  written into it, so it gained a keyword on every run; it now lives in
  `.state/last_status` and is shown in **More -> About**
- The backup page makes **one** CLI call instead of two (`--backup-json`), reads
  each snapshot's manifest from a sidecar written at snapshot time instead of
  decompressing the archive, and measures all snapshots with a single `du`
- The docs are no longer inlined into the WebUI bundle: opening a document
  fetches that one file from `webroot/docs/`, so the first paint carries 12
  documents less

### Added

- The backup card is back on the home page, with the shape it used to have: one
  button snapshots now, the other opens the snapshot page. It reports the count
  and the newest snapshot

### Style

- Dialogs use the same 16px corner radius as the cards around them instead of
  Material's 28px, which read as something bolted on

## [v2.3.1]

The shipped scripts moved into the config directory, but the editor still had
their pencil button removed and their delete button in place: the door was open
and the handle was taken off.

### Fixed

- **Shipped scripts can be edited and saved again.** The pencil is on every
  card; saving writes into `/data/adb/nesusfsm/scripts/bundled/`, the copy that
  runs
- A shipped script you saved is **kept** when the module updates: the seed only
  replaces a live file that is still byte-for-byte what the last seed wrote.
  `--seed-runtime --force` puts the original back
- Saving a shipped script no longer claims an approval was revoked; it says the
  edit is kept across updates
- Delete is hidden on shipped cards: the file belongs to the build, removing it
  only lasted until the next reseed. The schedule switches are the way to turn
  one off

## [v2.3.0]

Scripts and config used to live in two different directories, so looking in the
obvious one found nothing. Everything that runs now lives in the config
directory, next to the config it belongs to.

### Changed

- **Layout**: `/data/adb/nesusfsm/scripts/bundled/` holds the five shipped
  scripts and `/data/adb/nesusfsm/runtime/` holds the Lua interpreter and
  `core/*.lua`. These are the copies that run. The module directory keeps the
  pristine originals for verification and as the fallback
- The installer seeds that live copy itself, from the freshly unpacked build, so
  the scripts appear where they are looked for **at install time** - the boot
  swap is no longer what makes them show up
- Every boot, `--sync-module` re-seeds only the files whose bytes differ, and
  removes live scripts this build no longer ships
- Config files follow the package's wording on upgrade: comments and layout are
  rewritten, every `KEY=value` is carried over, so a stale comment never
  survives and no setting is lost
- `meta/` notes refresh the same way, but only when untouched - a note you
  edited is left alone and reported as kept

### Added

- `--seed-runtime` to redo the seeding by hand
- `--run-script` accepts `bundled:name.lua` and `user:name.lua`

## [v2.2.3]

The install was landing; the directory being read was the wrong one. KernelSU
unpacks an update into `/data/adb/modules_update/nesusfsm` and swaps it into
`/data/adb/modules/nesusfsm` at boot. Until that boot, the module directory - and
therefore the version banner - still shows the previous build, which is
indistinguishable from a failed install.

### Added

- **`--apply-staged`**: copies a staged update over the installed module without
  a reboot, verifies the version and script count after the copy, then removes
  the staged tree so the next boot has nothing to swap
- `--status` prints a `staged` line, and the banner prints `Staged: vX (not
  applied yet)` whenever the two versions differ
- `--diagnose` reports what is staged

## [v2.2.2]

Every round of "the new scripts did not arrive" was argued without a record of
what is on the device. This version makes one.

### Added

- **`--diagnose [path]`**: writes one file with the module listing and version,
  the payload verification, the three stage lists, the data directory, the exact
  bytes and head of the JSON the WebUI receives, the install log and the last
  payload check. Default path `/data/local/tmp/nesusfsm-diag.txt`
- The script page's empty state now says where to send that file instead of
  "No scripts yet", which reads like an empty install even when the payload is
  fine

### Changed

- **An incomplete package aborts the install.** No Lua binary or no scripts in
  the zip used to print a warning and continue, producing exactly the device
  that "looks updated and does nothing". It now stops with
  `install ABORTED; re-download the package`

## [v2.2.1]

"You deleted the old scripts and they came back" was a real loop, not an
impression: a restore carried them back, and a purge put them in `scripts/legacy/`
where they still counted as files.

### Fixed

- **A restore no longer puts shell scripts back, not even in `legacy/`.** 2.1.3
  moved them there, which meant every restore of a pre-Lua snapshot rebuilt the
  archive the user had just deleted. They are dropped, and the output says
  `skipped N shell script(s) from this snapshot: they cannot run`
- **The shipped `nesusfsm_*.sh` wrappers are now deleted, not archived.** They are
  the module's own old code; there was never anything of the user's in them, and
  keeping them is what made a cleaned device still look full of shell scripts.
  `scripts/user/*.sh` that are *yours* are still archived, unless you say
  `--purge-legacy --delete`
- **Archived wrappers are cleaned out of `legacy/` too**, so a device that had
  already been through 2.1.x ends up with an empty `legacy/` as well
- **`tmp_uname.txt`** (a 1.x scratch file nothing reads) is removed on purge

### Added

- **`--purge-legacy --delete`**: also drop *your own* old `.sh` bodies and remove
  `legacy/` entirely, for "I really do not want any of this"

## [v2.2.0]

The installer is rewritten around one rule: the payload is proven, not announced.
Every previous attempt could only say "installed"; this one can say what is on
disk, file by file, and refuses to call a half-copied payload a success.

### Added

- **`payload.md5`** ships in the module: name + md5 for every file the build
  produced (config templates and `custom.css` excluded, they are consumed by the
  install). `nesusfsm --verify [--quiet]` checks all of them and exits non-zero
  on any stale or missing file
- **`--verify --record`** writes the result to `.state/payload_check`; the boot
  hook runs it, so `--status` gains `verified : ok <time> v2.2.0 ok=81 stale=0
  missing=0` and a device can be diagnosed without guessing
- **`--status` reports `bundled` and `payload`**: how many scripts this build
  ships, how many are registered for `early` / `boot`, and the manifest size

### Changed

- **`customize.sh` rewritten as six numbered phases**: payload, data, configs,
  system, handover, report. Nothing in the config phase can affect the data
  phase, and the install prints the scripts it registered (with stage) before it
  asks anything about configs. The prompt says out loud that it is about the
  config files only
- The `keep your configs` answer no longer leaves the install silent about
  everything else: the payload list, the registered stages and the log path are
  printed either way

## [v2.1.4]

The installer decides about config files; it never decided about scripts. What it
never did was *prove* that, and on a hot install the new payload is copied over the
old one instead of replacing it, so old scripts can outlive an update that says it
succeeded.

### Added

- **`--sync-module`**: this build ships `scripts.manifest`; anything in the
  module's `scripts/` that is not on the list is a leftover and is removed by
  name, and anything on the list that is missing is reported as a broken payload.
  Runs at boot, after a hot install, and on demand
- **The install prints its payload**: every bundled script with the stage it was
  registered for, before the config question is even asked. "I kept my configs"
  no longer means "and I cannot tell what else changed"
- **`--status` gained `bundled` and `payload` lines**: `5 script(s), early=2,
  boot=3` and the manifest count, so a device can be checked instead of guessed
  at

### Changed

- The keep/replace prompt now says in the output that it is about the config
  files only and that the scripts are installed either way

## [v2.1.3]

The `.sh` files kept coming back because two things were feeding them back in:
every snapshot carried a second copy, and restoring one put that copy on disk.

### Fixed

- **Snapshots no longer carry a shell script twice.** `scripts/` was copied whole,
  so each snapshot held the 11 `nesusfsm_*.sh` in `legacy/` *and* a stray copy in
  `scripts/` itself. The stray ones are dropped when the snapshot is written; the
  bodies stay once, in `scripts/legacy/`
- **A restore cannot undo the migration any more.** Whatever comes back as `.sh`
  under `scripts/` or `scripts/user/` is moved to `scripts/legacy/` and named in
  the output, even when the snapshot is from before the Lua layout
- **The boot sweep runs before the settle delay** instead of two minutes into it,
  so the layout is clean as soon as boot completes
- **`--status` printed an empty reason next to the latest snapshot.** The reason
  moved into the archive's `MANIFEST` in 2.1.0; the status line still read the old
  sidecar file and showed `()`

### Note

On a device that already shows the strays, `su -c 'nesusfsm --purge-legacy'`
clears them without waiting for a reboot or a reinstall.

## [v2.1.2]

Two things the 2.1.x line got wrong in ways you could see: an install that left the
old shell layout in place, and two different "backup" buttons that were not the
same backup.

### Fixed

- **A leftover `.sh` is now swept from every place it can hide.** The purge only
  looked at the 1.x flat `scripts/` directory, so a shell script that survived in
  `scripts/user/` — or an old one still sitting in the module's own `scripts/`
  after a copy-over install — stayed there for good. All three locations are
  swept on install, on hot install and on every boot; the bodies move to
  `scripts/legacy/` and the stage lists drop the names
- **Editing a script can no longer open a blank editor.** The editor rebuilt the
  path as `scripts/user/<name>` instead of using the path the module reported, so
  any card whose file lived elsewhere opened an empty document with a template
  that was never the file. It reads `path` from `--scripts-json`, and says so when
  there is no file instead of pretending
- **Shipped scripts have no edit button.** Their files are replaced by the next
  update; the gear (read-only) is the way to look at them
- **Install output now says what the migration did**, and keeps saying it:
  `/data/adb/nesusfsm/.state/install.log` (`nesusfsm --install-log [n]`) plus a
  closing line with the number of shell scripts left on disk. `--status` also
  reports `N lua, N stray shell, N in legacy`

### Changed

- **One backup place.** The home page and the More page both carried an
  export/import pair that tarred the config dir and had nothing to do with the
  snapshot system, so "backup" meant two different things in two different
  screens. Both are gone; the backup page gained a *Portable archive* section
  with the same export/import, next to the snapshots it belongs with

## [v2.1.1]

A patch release: every entry here is a defect that shipped in v2.1.0, nothing new
was added to the surface. Upgrading is recommended for anyone who installed 2.1.0.

### Fixed

- **Configs were never seeded on a first install.** `--migrate` runs before the
  seeding step and creates `/data/adb/nesusfsm`, so the installer decided the
  device was upgraded and asked "keep your configs?" instead of seeding the
  defaults. The answer is now taken before migrate touches anything
- **Stage lists were written as a bare `bundled:`.** `script_needs_config` wrote
  the caller's loop variable, so both lists ended up with the right number of
  empty entries and none of the five built-in scripts was registered. Renamed the
  helper's variable; the lists now land with their file names
- **`needs` could not be read during an install.** `needs_of` asked the
  *installed* module's Lua binary, which does not exist yet while updating, so
  every script looked like it declared nothing. A shipped script that writes your
  config was registered even when you never pressed volume up. It now reads with
  the source tree's binary and says so out loud when it cannot
- **A shipped script that writes your config is no longer registered silently.**
  Anything declaring `needs = "config"` is left out of the stage lists unless you
  hold VOLUME UP during that install; the file stays on disk and can be enabled
  in the UserHub. The consent is asked before anything is written, not after
- **More page went blank after opening a document.** The slide menu re-queried
  "the active page" when closing, but the router had already switched pages, so
  the page that opened it stayed shifted off-screen. The host page is remembered
  now, and hiding a view clears `menu-open` as well
- **The gear button was invisible on shipped scripts.** It was only rendered for
  user scripts, which hid the capability switches entirely. Every card has it now;
  on a shipped script the dialog opens read-only (meta fields and save disabled)
- **A package without config templates aborted the install.** `exit 0` on the
  missing-`configs/` check swallowed the symlink, the hot-install request and the
  SUSFS checks. Seeding is skipped instead, the rest of the install runs
- **Hot install refused to ask on managers that stay quiet.** An empty
  `KSU_HAS_HOT_INSTALL` was treated as "not supported", so the update fell back to
  a reboot. The request is always made now (an unsupported request is ignored) and
  the installer says which of the two happened
- **Hot install claimed success without checking.** `hotinstall.sh` now waits for
  the new maintenance loop and reports when it did not stay up, instead of leaving
  a module that looks installed and does nothing until the next boot

### Changed

- `usage.md` / `usage_zh-CN.md` gain an "Upgrading from 1.x / 2.0" section: what
  the installer moves, what it rewrites, what stays, and the manual
  `nesusfsm --migrate` for people who would rather run it themselves

## [v2.1.0]

The capability model grows the missing half: a grant now belongs to the content
it was given for, `needs` is graded and reviewed per group instead of confirmed
in bulk, and both the approvals and the switches travel with a snapshot.

### Added

- **`core.caps` and `core.needs`**: a script can read the groups this run was
  allowed and the groups it declared, so it can do less on purpose (skip the
  write, log why) instead of dying on the first call. A report, not a handle:
  the check still happens on every call. Core `1.3.0.0`
- **`needs` is graded**: `kernel` low, `config` medium, `files` high, shown with
  the function names and line numbers that use each group. A group used but not
  declared is called out and stays unticked, so the run fails where it would
  have reached instead of writing the config quietly
- **`--caps-log [n]`** and `$STATE_DIR/script_caps.log`: every capability change
  as `time`, script, `old -> new`, user. Capped at 200 lines
- **snapshots carry the decisions**: `script_trust`, `script_caps` and their log
  are inside a snapshot and restored with it. Both are md5-bound, so a restored
  entry can only match code that came out of the same archive. A restore names
  the scripts it revived
- shipped scripts have fixed capabilities (`clean-markers` is `read,kernel,files`
  because it deletes the susfs markers): the gear button shows them read-only,
  and `--set-script-caps` refuses them. The lever for one you do not want is its
  stage, not half a permission

### Security

- **a grant is bound to the file's md5** (`.state/script_caps` is now
  `<file> <md5> <caps>`). Before this, the record was keyed by file name alone:
  an author could replace a low-privilege script with a high-privilege one and it
  kept whatever the user had allowed the old version. Records in the old format,
  and records whose md5 no longer matches, now fall back to `read,kernel` and the
  card says "permissions to confirm"
- **the review no longer misses `core.x()` / `env.x()`**: a call behind a dot was
  skipped, so `core.add(...)` and `env.remove(...)` reached the same functions as
  the bare form while never appearing in the report the user approves

### Changed

- a snapshot is one `.tar.gz` again: the description moved inside as `MANIFEST`,
  no sidecar `.meta`. Snapshots taken before this keep working through their
  sidecar
- the snapshot fingerprint includes the three `.state` files, so switching a
  capability on is itself a change worth a snapshot
- the consent dialog asks per group with evidence, not once for everything; the
  gear dialog labels a group the author never asked for, and shows a read-only
  note on shipped scripts

### Fixed

- `clean-markers` used `remove()` while declaring `needs = "kernel"`, which would
  have been refused the moment files was off by default

## [v2.0.0]

The first release of the 2.0 script system. User scripts are Lua, run by the
bundled Lua 5.4.9 inside a whitelist sandbox; `.sh` is never executed. The two
`1.6.x` tags were renumbered to `2.0.0-rc1` / `2.0.0-rc2` — see `VERSIONING.md`:
they replaced the whole runtime, and both shipped without their bundled scripts.

### Added

- **capabilities: the user decides, per script, what it may do**. Four groups —
  `read` (always allowed, no switch), `kernel`, `config`, `files` — behind the
  gear button in the UserHub, stored one line per script in
  `.state/script_caps`, enforced by the host for `apply`/`set`/`add`/`remove`
  rather than trusted from the UI. An author can say
  `meta{ needs = "kernel,config" }`; that is a request, and if the user has not
  allowed a group the script is refused before its first line runs, with an
  error naming the group. Importing such a script asks once more, and the script
  card shows what it is missing. The five shipped scripts declare
  `needs = "kernel"` and nothing else
- **Lua highlighting in the editor**, picked by extension: the shared editor
  used the shell mode for everything, so a `.lua` script got shell keywords
- `--script-caps <file>` and `--set-script-caps <file> <csv>`; `--scripts-json`
  carries `caps` per script and `needs`/`backup`/`author`/`scratch` in `meta`

- **`meta{}` editor in the UserHub**: the gear button on a script opens a form
  for name, author, description, tags and the private scratch policy, instead of
  hand-editing the block. Only the fields that changed are rewritten, through
  `--set-script-meta` and a string-aware parser, so a value may contain commas,
  quotes or braces
- **`--set-script-meta <file> <key> <value>`**, plus `module/core/metaedit.lua`:
  atomic rewrite of one field of the block. If the bytes outside the block are
  unchanged, an approval the user already gave survives; change the code and the
  script goes back to "needs approval"
- **a Scripts document** (`webui/docs/scripts.md`, `scripts_zh-CN.md`): the API
  table, the `meta{}` fields, the scratch rules, the shell/Lua translation table
  and the budgets, moved out of the usage page
- **`tools/check-core-version.sh`**, wired into the build: four-part core
  version format, every shipped script must fit the shipped core, and a changed
  API surface without a bump fails the build
- `VERSIONING.md`: the numbering rule for both the module version and the core
  API version, including the renumbering table

### Security

- **snapshots cover everything the module keeps**: configs, `meta/`, user
  scripts, both scratch areas, crontabs, the WebUI stylesheet, `module.prop`.
  Restoring puts them back, and the fingerprint that decides whether a snapshot
  is worth taking now includes `scripts/` and `meta/` too. Two documented
  exceptions: rename a data file to `*.nobak`, or declare `backup = "off"` in a
  script's `meta{}` — the second one is shown in the review report, because an
  unprotected script is a decision the user should see before approving it. The
  approval list and the capability switches are deliberately *not* in a snapshot
- **`remove()` no longer accepts `/dev`**: it is shared storage and temp that a
  script has any business deleting, not device nodes. Dropping a root is a
  breaking fix, and `describe` also grew two fields this round, so the core is
  **1.2.0.0**

- **`add()` could write outside the config dir**: the list name went straight
  into a path, so `add("../../..", ...)` created any `.txt` the module could
  write. Only `sus_paths`, `sus_paths_loop`, `sus_maps`, `kstat_paths` and
  `open_redirect` are writable now, and anything else is an error
- **`--run-script` never checked the approval**: the boot stages did, the manual
  and cron path did not, so a script whose approval was revoked by an edit still
  ran from cron. It now uses the same gate and exits 3

### Fixed

- editing tags wrote a `#tags=` line that no longer exists in a Lua script, so
  the button silently did nothing; the meta form replaces it
- the author field was hardcoded empty in the script list even when the file
  declared one; `--describe` now returns `author` and `scratch`
- opening a script that could not be read filled the editor with
  `#!/system/bin/sh`; the fallback is now a Lua template
- a script saved from the editor kept mode 755 from the shell era; new and saved
  scripts are 644, the host is what runs them
- saving code from the editor now says the approval is gone instead of claiming
  the file was saved as usual
- `setFabIcons` was called by the UserHub entry point but had been deleted in a
  refactor: opening the tab threw, and the new-script and import buttons never
  got wired. Restored
- three of the five sort modes did nothing: the list comes from `--scripts-json`
  in directory order, and the old `ls` flags were gone. `--scripts-json` now
  carries `mtime`, and name/mtime ordering happens in the page
- the cron row wrote a bare file name, so a bundled script scheduled from the
  UserHub could never be resolved; it now uses the `bundled:` registry name
- `check_susfs_tool` and `check_kernel_susfs` were called by the installer, the
  early stage and `--status` but no longer existed, so every install printed
  "not found" and the status line always said "not confirmed"
- a bare `-----` separator line in `customize.sh` was executed as a command on
  every install
- **bundled scripts were deleted at install time**: they lived in
  `module/configs/scripts/`, and `customize.sh` ends with `rm -rf $MODPATH/configs`
  — so on a real device the five scripts were gone before the first boot and
  every stage logged "script not found". They now live in `module/scripts/`, and
  the notes in `module/meta/`, both outside the directory the installer removes
- **migration now runs before anything is seeded**, as the first statement of
  `customize.sh`, and loads its library from the new module instead of the
  installed one; `post-fs-data.sh` also sweeps every boot. A half-finished
  upgrade can no longer leave 1.5.x `.sh` wrappers sitting in `scripts/`

### Changed

- **the private scratch lifetime is the script author's decision, not a user
  switch**: declared as `meta{ scratch = "persist" }`, enforced by the core host
  before the script runs, shown in the review report. The `SCRATCH_PRIVATE_MODE`
  key and the WebUI switch are gone, and migration removes the key if 1.6.1
  already wrote one
- `--purge-legacy`: removes shipped `nesusfsm_*.sh`, parks any other `.sh` in
  `scripts/legacy/`, idempotent, called from the installer and every boot

## [v2.0.0-rc2]  (renumbered from v1.6.1)

### Changed

- **config files carry exactly one comment line now**: `#id <file name>`. Every
  human note moved to `meta/<file>`, seeded from the module and never rewritten
  by a tool again, so a boot-time list rewrite can no longer eat the comments.
  `nesusfsm --meta sus_paths.txt` prints them; the WebUI shows them in a
  collapsible panel above each editor
- **migrating notes is lossless**: on upgrade every comment found in the user's
  config is appended to `meta/<file>` under a `moved out of ... on 1.6.1`
  heading, then the file is rewritten with the sentinel plus its data
- **`--set-config KEY VALUE`**: one atomic config write. The toggles on the susfs
  page use it instead of `sed -i`, which could truncate the file on a crash
- **shipped shell wrappers are swept on every migrate**, even when the marker
  says the layout is already migrated, so a half-finished upgrade heals itself

### Added

- **WebUI**: importing a script now opens the review dialog and only the confirm
  button approves it; a "keep private scratch across reboots" switch on the
  UserHub page drives `SCRATCH_PRIVATE_MODE`; new scripts are `.lua` with a
  template; the empty state and import copy no longer talk about `.sh`

## [v2.0.0-rc1]  (renumbered from v1.6.0)

### Changed

- **user scripts are no longer shell**. `.sh` under `scripts/` is not executed
  at all any more; it is moved to `scripts/legacy/` on upgrade and kept only for
  reference. A script is a `.lua` file now
- **scripts run inside a host with a whitelist** (`core/host.lua`, bundled
  static Lua 5.4.9, arm64). The sandbox has no `io`, `os.execute`, `os.getenv`,
  `require`, `load`, `dofile`, `debug` or `package`. Verified: six escape
  attempts, six `blocked`
- **kernel and config calls are transactional**. `apply()` / `hide_*()` /
  `add()` / `set()` are queued and flushed only when the script finished
  cleanly; a script that dies leaves the system untouched
- **budgets**: 10 s at `post-fs-data`, 60 s at `boot-completed`, 120 s for cron
  and manual runs, 24 MB of memory. Exceeding either aborts with nothing applied
- **the bundled scripts only push to the kernel**. `hide-maps`,
  `hide-paths-loop`, `clean-markers`, `spoof-uname`, `spoof-cmdline` never write
  a config list, so machine-generated entries no longer accumulate in
  `/data/adb/nesusfsm`

### Added

- **static review** (`--review`, `--review --json`, `core/review.lua`): tokenizes
  the script and lists every privileged call with line numbers, risk level and
  literal arguments, plus anything that hits a blocked library. Never executes
  the script
- **approval bound to content** (`--approve`, `--revoke`): a user script does not
  run until its exact md5 was approved. Editing one line revokes it
- **WebUI**: the script list comes from `--scripts-json` (one call, no header
  parsing in JS); running an unapproved script opens the review first and only
  the confirm button approves and runs it; new scripts are created as `.lua`
  with a template; an "unapproved" badge marks the card
- **scratch areas** under `scripts/scratch/`: private per script
  (`priv/<scope>/<id>/`, name derived from the script id, policy set for the
  whole area via `SCRATCH_PRIVATE_MODE=run|persist`) and a public one shared for
  a single run (`shared/`, wiped at both ends)
- **`--migrate`**: rewrites the stage lists, deletes the shipped `.sh` wrappers,
  parks user `.sh` files in `scripts/legacy/`, drops dead cron entries, and
  registers the five bundled scripts. Runs from `customize.sh` and
  `hotinstall.sh`

### Fixed

- **first install seeded nothing**: `customize.sh` only copied configs when
  `/data/adb/nesusfsm` already existed, so a fresh install ran with no
  `config.txt` and no stage lists
- `--run-script` on a path outside the script directories is refused

## [v1.5.2]

### Added

- **`tools/check-config-writes.sh`**: a static check that answers "does this
  shell script write into `/data/adb/nesusfsm`?". Only `nesusfsm.sh`, `utils.sh`,
  `customize.sh` and `uninstall.sh` are allowed to; every other script must hand
  a `.txt` list to the CLI. It resolves per-file variables, ignores `>/dev/null`
  and `2>&1`, and flags `>`, `>>`, `sed -i`, `cp`, `mv`, `rm`, `tee`, `truncate`,
  `touch`, `dd` against the config dir. `local-build.sh` runs it before
  packaging and refuses to build on a violation

### Changed

- **the bundled scripts keep their temporaries on tmpfs** (`/dev`, falling back
  to `/data/local/tmp`) instead of writing `tmp_*.txt` straight into
  `/data/adb/nesusfsm`. Seven of them did, and a script killed mid-run left those
  files in the config dir forever — the checker above flags exactly that

## [v1.5.1]

### Fixed

- **the shipped boot scripts rewrote their config file on every boot** even when
  nothing had changed. They pass a list file to `--apply-*` on every boot by
  design, and `append_to_default` merged it and then always `mv`'d the result
  over `kstat_paths.txt` / `sus_paths.txt` / `sus_maps.txt` / `open_redirect.txt`
  / `cmdline_or_bootconfig.txt` — so the mtime churned on every boot, during
  post-fs-data, the one stage this module promises not to write in. The merge
  result is now compared with the file first and an unchanged config is left
  alone (`[=] <file> already up to date`), which also stops the pointless
  autobackup attempt behind every no-op append

## [v1.5.0]

Updates no longer ask for a reboot.

### Added

- **hot install on update** (`customize.sh` + `hotinstall.sh`): KernelSU's
  `MODULE_HOT_INSTALL_REQUEST` takes the new module directory live without a
  reboot. This module has nothing that only a boot can apply — no `system/`, no
  `system.prop`, no `initrc`, no `preinit` — so the install only forces one when
  it has to: a first install (nothing is running yet) or a MAJOR version bump
  (the release step allowed to change configs, paths or the boot contract).
  Older KernelSU without hot install support falls back to the reboot it always
  did, and says so in the installer output
- `hotinstall.sh` runs after the swap: stops the old maintenance loop (KernelSU
  does not do that, and the loop keeps executing old code from the moved-aside
  directory), clears the staging dir and lock a mid-snapshot `TERM` can leave
  behind, resyncs the cron schedules against the new script names, then starts
  the new loop
- `NESUSFSM_SKIP_SETTLE=1` lets that start skip the 120s boot settle delay —
  the system is already up, there is nothing to wait for

### Note

Configs in `/data/adb/nesusfsm` are never touched by an install, hot or not.
`sepolicy.rule` rules and `/system` mounts would only refresh on a reboot, and
this module has neither.

## [v1.4.0]

Audit round: the bugs found by reading the whole tree, plus a real build/release
process.

### Fixed

- **update install could abort itself** (`customize.sh`): with no volume key
  pressed, the "update the configs?" prompt defaulted to *yes*, then the "did you
  back up?" prompt defaulted to *no* and called `exit 1`, failing the install
  half-way. Both prompts now default to the safe answer (keep your configs), the
  two volume keys are distinguished instead of "UP vs everything else", and
  nothing in the installer can abort an update any more
- **`--restore` had no safety net**: it overwrote the config dir with no way
  back. It now takes a `pre-restore:<snapshot>` snapshot first, so a wrong
  restore is itself restorable
- **`--apply-uname <file>` rewrote `uname.txt` non-atomically** — `grep -v > file`
  truncates the live file before writing it, which is exactly the
  crash-leaves-an-empty-config failure this module exists to prevent. Now
  temp + rename, and the pointless `.bak` is gone
- **`.stage.*` / `.restore.*` / `.heal.*` leftovers** from a killed snapshot were
  never cleaned and *were* counted by `du` against `BACKUP_MAX_MB`, so they could
  evict real snapshots. Swept before every snapshot now
- **busybox was a hard dependency of `--apply-* <file>`** while documentation
  called it optional: `append_to_default` and the list dedupe ran `busybox awk`
  unconditionally. Both now fall back to plain `awk`
- **`version_ge` broke on tagged versions**: `v2.2.0-rc1` produced a numeric test
  error, which the caller read as "unsupported susfs". Non-numeric suffixes are
  stripped before comparing
- **`uninstall.sh` left `crond` running** with a crontab pointing at scripts that
  no longer exist; it is killed on uninstall
- **`cron.log` grew without bound**; rotated to the last 500 lines past 256 KB
- **status/backup intervals were read once at service start**, so changing
  `STATUS_UPDATE_INTERVAL` in the WebUI did nothing until reboot. Re-read every
  tick
- **`--help|*` swallowed typos**: an unknown flag printed help and exited 0. It
  now prints the offending flag and exits 1
- `BACKUP_MIN_INTERVAL` fallback was 60 while the shipped default is 300
- the WebUI log viewer injected log text with `innerHTML` unescaped (user paths
  and script names could break the layout); it goes through `escapeHtml` now
- saving an **empty** config produced a 0-byte file, which `--self-heal` then
  treated as crash damage and restored over. Empty saves write `# empty` instead

### Changed

- **snapshot commands are serialised**: snapshot, restore and self-heal take a
  reentrant lock directory (`.lock`, stale after 5 s) so the WebUI save path and
  the service timer can no longer prune each other's snapshots
- **change detection uses content hashes** (`md5sum`, falling back to `cksum`)
  instead of `ls -l`: two edits in the same second, or an edit that keeps the
  size, now count as a change
- links that pointed at upstream accounts or at a repository that does not exist
  (`weblate`, Telegram group, GitHub issues, "author" / "repo" in About) are
  removed; the About dialog shows this project instead of someone else's profile
- every shipped UserHub wrapper script now says `#author=NeSuSFSM`
- `package.json`: author/project name/version fixed, `lint` no longer silently
  rewrites files (`lint:fix` does that instead), pnpm version aligned
- dead code removed: unused imports across the WebUI (14 lint errors → 0), the
  duplicate `refreshListIfDirty`, the orphaned "add a language" dialog

### Build

- the WebUI build fingerprint now includes `*.md` — editing a document used to
  be invisible to the cache and shipped stale docs
- `LICENSE` and `NOTICE` are copied into the zip: GPL-3.0 requires the license to
  travel with the binary, not just with the repository
- `local-build.sh` refuses to build when `versionCode` does not match
  `MAJOR*10000 + MINOR*100 + PATCH`; the zip is named after the version
  (`nesusfsm_v1.4.0.zip`) instead of the code
- **WebUI bundle split**: CodeMirror and `marked` are now dynamic imports, so the
  first paint no longer carries them. `index.js` went from 698 KB to 357 KB
  (gzip 198 KB → 89 KB); the editor chunk (292 KB) loads the first time a file is
  edited, `marked` (45 KB) the first time a document is opened

### Project

- the tree is under git now, with tags per release and the versioning rule
  documented in `README.md`

## [v1.3.2]

Donation cards removed.

- the support/donate card on Home (`#support-card`) and the donate box on More
  (`#donate-link-btn`) are gone, together with their click handlers, their CSS and
  the `donate_title` / `donate_link_label` / `donate_home_hint` strings in every
  locale file. Both opened the upstream author's sponsor page while carrying this
  fork's name in the label, which was misleading in exactly one direction
- also dropped the `resusfs_support_dismissed` localStorage flag handling that
  belonged to the removed card

## [v1.3.1]

Documentation is part of the module now, and there is a document for the backup page.

- **docs are bundled, not fetched**: `utils/docs.js` no longer requests
  `raw.githubusercontent.com/ahmed-alnassif/...` (a repository that does not exist);
  the Markdown in `webui/docs/` is imported at build time with `?raw`, so opening a
  document is instant, offline, and cannot break when GitHub is unreachable or the
  branch is renamed
- **English + Simplified Chinese** for every document; the language follows the UI
  language (anything starting with `zh` gets the `_zh-CN` file)
- **new document for the Backup page** (`backup.md` / `backup_zh-CN.md`): where
  snapshots live, what is tracked, retention keys, the early-boot write ban, restore
  and self-heal semantics, and how to rescue a `module.prop` that lost its
  description
- documents rewritten for this fork: the LKM sections and every reference to
  downloading `ksu_susfs` are gone, the CLI table matches the current subcommands,
  and the translation guide describes editing `locales/strings/*.xml` instead of a
  Crowdin project
- `more` page lists the new document; `more_backup` added to `en.xml` / `zh-CN.xml`
- removed the stray `<script src="./utils/docs.js">` entry from `index.html` (the
  module was already imported through `more.js`, so it was bundled twice)
- removed `module/late-load.sh`, orphaned since the hot-install hook was dropped

## [v1.3.0]

No more downloads, plus a backup page.

- **`ksu_susfs` download logic removed**: `download_file` and `update_susfs_tool` are
  gone, `--update-tool` no longer exists, and nothing in this module touches the
  network. If `ksu_susfs` is missing, install and its status line tell you to put the
  file at `/data/adb/ksu/bin/ksu_susfs` yourself
- the small FAB on Home and SuSFS now triggers a snapshot instead of a download
- **new Backup page** (`page/backup`): snapshot count, size in use, retention, auto
  backup state, boot stage, `module.prop` cold-copy state, a newest-first snapshot
  list with one-tap restore, and *Back up now* / *Self-heal* / *Refresh* buttons
- new machine-readable CLI output so the UI never parses log text:
  `--backups-json` and `--backup-status-json`
- **i18n**: English and 简体中文 are the two maintained locales. 26 new keys, the 27
  keys `zh-CN` was missing, and ~30 machine-translated entries fixed (`向上路径` for
  "Sus Paths", `未命名Spoof` for "Uname Spoof", `启用_avc_log_spoofing`,
  `ReSuSSFS`/`ReSFS` brand names, `simmonpunk`, `:red_heart`, `行 动`, `瓷块` …)
- every other locale is an empty stub and falls back to English

## [v1.2.0]

Hardening pass on the status writer, `module.prop`, backups and the build.

- **status writes are hard-blocked during early boot**: `post-fs-data` sets
  `boot_stage=early`, and `--status-report` refuses in that state even with
  `--force`; `boot-completed` (or the service, as a fallback) sets it to `late`
- **`module.prop` cold copy**: `module.prop.keep` in the backup dir, rewritten only
  when `versionCode` changes. If the prop is left with nothing but a description
  line, or gets truncated to 0 bytes, it is restored from that copy before any
  status write and by `--self-heal`
- **snapshots are compressed**: `snap-<time>.tar.gz` using the tar+gzip Android
  ships (toybox) or busybox; plain directory snapshot only when neither exists
- **retention limits**: `BACKUP_MAX_AGE_DAYS` (7), `BACKUP_MAX_MB` (20) and
  `BACKUP_MIN_INTERVAL` (300s) added on top of `KEEP_BACKUPS` (12)
- `--backups` now prints the retention limits and the size in use
- `--status` reports backup size, retention, cold-copy state and boot stage
- **build reuses caches**: `webui/node_modules` persists, `pnpm install` is skipped
  when `package.json`/lockfile are unchanged, and `vite build` is skipped when
  nothing under `webui/` changed (`.build-cache/deps.md5`, `webroot.md5`);
  `--force`, `--skip-webui`, `--clean` flags added; build happens in place so
  `module/` is directly flashable

## [v1.1.0]

Rename and crash-safety pass.

- project name is **NeSuSFSM** / **NewSuSFSManager** (module id, paths and the CLI
  name stay lowercase `nesusfsm` so the shell and file paths do not change)
- `service.sh` no longer rewrites `module.prop` every 5 seconds; one 30s tick drives
  a throttled status write (`STATUS_UPDATE_INTERVAL`, default 600s) and a periodic
  snapshot (`AUTO_BACKUP_INTERVAL`, default 1800s)
- no status write before `sys.boot_completed` + `STATUS_MIN_UPTIME` (default 120s),
  and no config writes at all during `post-fs-data`
- added the backup subsystem: snapshots in `/data/adb/nesusfsm_backups/snap-*`,
  taken after every config change and on a timer, rotated by `KEEP_BACKUPS` (12)
- added `--backup`, `--backups`, `--restore`, `--self-heal`
- `self-heal` restores tracked files that vanished or were truncated, and
  `module.prop` from `module.prop.baseline`
- every write is now temp-file + rename, including the WebUI config editor, the
  toggle save and the UserHub script save
- WebUI saves trigger a snapshot; `--status-report force` bypasses the throttle
- `config.txt` documents the new keys

## [v1.0.0] — fork of ReSuSFS v26.10.23

`nesusfsm` starts from upstream ReSuSFS `v26.10.23` (`versionCode 22`) and removes
everything that touches the kernel side.

### Removed

- `get_susfs_guard_lkm`, `download_susfs_guard_lkm`, `load_susfs_lkm`,
  `export SUSFS_LKM` — the entire LKM download/load path
- `insmod` / `rmmod` / `susfs_insmod` / KMI-to-`.ko` mapping
- `load_susfs_lkm` call in `post-fs-data.sh`
- `download_susfs_guard_lkm` calls in `customize.sh` and `action.sh`
- `update_susfs || exit 1` hard failure at install and on Action
- `lkm` tag and "Built-in & LKM Supported" claims in `module.prop` / `module.yaml`
- `updateJson` (it pointed at the upstream repo, so this module would have been
  silently replaced by upstream releases)
- upstream `.github/` CI, funding and community links

### Changed

- module id / paths / symlink renamed to `nesusfsm`
  (`/data/adb/modules/nesusfsm`, `/data/adb/nesusfsm`, `/data/adb/ksu/bin/nesusfsm`)
- main CLI `ReSuSFS.sh` → `nesusfsm.sh`; `ReSuSFS_apply-*.sh` → `nesusfsm_apply-*.sh`
- `utils.sh`: `update_susfs` → `update_susfs_tool` (opt-in only, via `--update-tool`);
  added `check_kernel_susfs` / `check_susfs_tool` as observation-only preflight
- `customize.sh`: portable volume-key detection (no bash process substitution),
  non-fatal when `ksu_susfs` is absent, removed the `hotinstall.sh` declaration
  (that file never existed upstream)
- `action.sh`: now runs `--reload` (reapply all configs) instead of downloading anything
- `uninstall.sh`: no longer deletes the shared `ksu_susfs` binary
- `status_report`: rewrites `module.prop` only when the status line actually changed
- `show_status`: prints a real kernel/tool/version/feature report
- banner no longer suppressed incorrectly when `WEBUI_QUIET` is unset

### Added

- `--reload` — reapply every late-stage config without rebooting
  (also wired to the module Action button and WebUI)
- `--update-tool` — refresh only the `ksu_susfs` userspace binary, arm64 only
- `NOTICE` with upstream attribution (GPL-3.0 derivative work)

### Unchanged

Config pipeline, `sus_paths_loop`, UserHub, cron scheduling, backup/restore, WebUI,
translations, GPL-3.0-only license.
