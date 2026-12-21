# NeSuSFSM — Usage

**NeSuSFSM** (*NewSuSFSManager*) is a **configuration manager** for SUSFS. It does not build, download, ship or load any kernel module: there is no `.ko`, no `insmod`, no per-boot load step. All it does is read your config files, call the `ksu_susfs` user-space binary that your kernel already provides, and keep those config files from being destroyed by a crash.

## Requirements

- **Kernel with SUSFS support.** Without it, `ksu_susfs` cannot do anything.
- **KernelSU** or a compatible fork (KernelSU-Next, SukiSU, …) — the module installs to `/data/adb/modules/nesusfsm` and needs the KSU WebUI to show its interface.
- **`ksu_susfs` binary at `/data/adb/ksu/bin/ksu_susfs`**, executable (`chmod 755`). This module does **not** download it for you: take it from your kernel build, your SUSFS release, or the manager that shipped it with your kernel, then place it there yourself.
- `busybox` for cron scheduling, or plain `awk`/`tar` from toybox. List merging and
  snapshots work with either; `--sync-cron-scripts` needs busybox specifically.

Install the zip in your root manager, reboot once, then open the module's WebUI from the manager.

Updates do **not** need that reboot when your KernelSU supports hot install: the
new files go live, the old maintenance loop is stopped and the new one started,
and your configs stay as they are. A reboot is still asked for on a first install
and on a MAJOR version bump. If the update changed how something is applied,
press Action once to reapply everything.

## Where things live

| Path | What it is |
| --- | --- |
| `/data/adb/modules/nesusfsm` | The module itself (pristine copies + built WebUI in `webroot/`) |
| `/data/adb/nesusfsm` | **Your config directory** — the only place you edit |
| `/data/adb/nesusfsm/scripts/bundled` | The five shipped `.lua` scripts - the copies that actually run |
| `/data/adb/nesusfsm/runtime` | The shipped Lua interpreter and `core/*.lua` - again, the live copies |
| `/data/adb/nesusfsm/scripts/user` | Your scripts — `.lua` only, shell is not executed any more |
| `/data/adb/nesusfsm/scripts/scratch` | Script scratch areas: `priv/<scope>/<id>/` per script, `shared/` for the run |
| `/data/adb/nesusfsm/scripts/legacy` | Old `.sh` files from before 2.0.0. Never executed |
| `/data/adb/nesusfsm/crontabs` | Generated crontab, only when cron is in use |
| `/data/adb/nesusfsm_backups` | Snapshots and the `module.prop` cold copy — deliberately kept **outside** the config dir |
| `/data/adb/ksu/bin/nesusfsm` | Symlink to the CLI, so `nesusfsm …` works in a root shell |

## Boot phases

| Script | Stage | What runs there |
| --- | --- | --- |
| `post-fs-data.sh` | early | Sets `boot_stage=early`. Applies `cmdline_or_bootconfig`, stages `kstat_paths`, applies `uname`, KSU settings, early toggles. **No status writes, no automatic snapshots in this stage.** |
| `boot-completed.sh` | late | Sets `boot_stage=late`. Mount hiding, `sus_paths`, `sus_paths_loop`, `sus_maps`, `kstat` update, settings, props. |
| `service.sh` | background | Timer snapshots, keeps the status line in `module.prop` fresh, fallback `boot_stage=late`. |
| `action.sh` | manual | Same as `--reload`: replay the late stage now. |

The early/late split is not cosmetic. Everything that must see the pre-mount state (kstat staging, uname, cmdline) has to run early; everything that must see the post-mount state (sus paths, sus maps, mount hiding) has to run late.

## Config files

Every config file starts with one comment line, `#id <name>`, and that is the
only comment in it. All notes live in `meta/<name>`: `nesusfsm --meta sus_paths.txt`
prints them, the WebUI shows them above the editor. A rewrite from any tool can
therefore never eat the explanation, and the file stays pure data.

## Config file reference

All of them live in `/data/adb/nesusfsm` and are plain text, one entry per line, `#` for comments.

| File | Purpose | Applied |
| --- | --- | --- |
| `config.txt` | `KEY=VALUE` toggles: mount hiding, logging, AVC spoofing, backup and status tuning | early + late |
| `sus_paths.txt` | Paths hidden with `add_sus_path` (static paths) | late |
| `sus_paths_loop.txt` | Paths re-flagged with `add_sus_path_loop` on every app spawn (paths that get recreated) | late |
| `sus_paths_wait.txt` | Paths that may not exist at boot; the watcher registers them when created and re-registers them after delete+recreate | late |
| `app_hide.txt` | Package names selected in the WebUI Root App Directory Hiding card; their `Android/data` and `Android/obb` sandbox dirs are hidden via `add_sus_path_loop`, waiting for dirs that are not created yet and re-hiding recreated ones | late |
| `sus_maps.txt` | Library paths hidden from `/proc/<pid>/maps` via `add_sus_map` | late |
| `kstat_paths.txt` | Paths whose `stat` is spoofed: staged `add_sus_kstat` early, committed `update_sus_kstat` late | early + late |
| `uname.txt` | `release=` / `version=` spoofed for all processes (`default` keeps the real value) | early |
| `open_redirect.txt` | `target redirected uid_scheme` entries for `add_open_redirect` | late |
| `cmdline_or_bootconfig.txt` | Replacement content for `/proc/cmdline` or `/proc/bootconfig` | early |
| `scripts_postfs.txt` | Script names to run in the early stage | early |
| `scripts_bootcompleted.txt` | Script names to run in the late stage | late |
| `scripts_cron.txt` | `min hour dom mon dow script.lua` schedule lines | cron |

## CLI

The CLI is the same code the WebUI calls, so anything you see in the app can be scripted:

```sh
su -c 'nesusfsm --reload'          # reapply everything now, no reboot
su -c 'nesusfsm --status'          # susfs version / variant / enabled features
su -c 'nesusfsm --backup manual'   # take a snapshot right now
su -c 'nesusfsm --backups'         # list snapshots
su -c 'nesusfsm --self-heal'       # restore missing/truncated configs
```

Other subcommands: `--action` (full apply), `--stage-early`, `--stage-late`, `--apply-sus-paths [file]`, `--apply-sus-paths-loop [file]`, `--apply-sus-maps [file]`, `--apply-kstat-add [file]`, `--apply-kstat-update [file]`, `--apply-open-redirect [file]`, `--apply-uname [file]`, `--apply-cmdline-bootconfig [file]`, `--apply-toggles <early|late> [file]`, `--run-script <file>`, `--run-postfs-scripts`, `--run-bootcompleted-scripts`, `--sync-cron-scripts`, `--restore [snap|latest]`, `--backups-json`, `--backup-status-json`, `--help`.

If a file is passed to an `--apply-*` command it is appended (deduplicated) to the default list before applying, which is handy for testing a list without touching the config dir.

## WebUI

Five tabs:

- **Home** — status line, susfs/kernel info, quick actions (reload, backup).
- **SUSFS** — editors for every config file above, plus the toggles.
- **UserHub** — your scripts: create, edit, import, review, run, and set boot/cron flags.
- **Backup** — snapshots, restore, self-heal, retention. See the *Backup* document.
- **More** — language, documentation, about.

Every editor writes atomically (`file.tmp` then `mv`) and takes a snapshot after saving, so a half-written config can always be rolled back.

## Typical tasks

**Hide a path that gets recreated** (TWRP folder, a tool dir): put it in `sus_paths_loop.txt`, not `sus_paths.txt` — `add_sus_path` is a one-time flag and is lost when the path is deleted and created again. If the path may not exist yet when boot finishes, put it in `sus_paths_wait.txt`: the watcher waits for creation and re-hides it after delete+recreate.

**Spoof the kernel release**: edit `uname.txt`, then `su -c 'nesusfsm --reload'`. `release=`/`version=` only; run `uname -r`/`uname -v` on your stock ROM for real values.

**Run something at boot**: put a `.lua` into `/data/adb/nesusfsm/scripts/user`, then switch it on for the early or the late stage in the UserHub. Its `meta{}` block supplies the title, author and description the list shows.

**Periodic job**: pick *every 30 minutes* on the script's card in the UserHub (that is what writes `scripts_cron.txt`), or add `*/30 * * * * my-job.lua` by hand and run `su -c 'nesusfsm --sync-cron-scripts'`. Requires busybox; output goes to `/data/adb/nesusfsm/cron.log`.

## Scripts

Scripts are `.lua` files run by the bundled Lua 5.4.9 inside a whitelist sandbox,
not by the shell: no `io`, no `os.execute`, no `require`. Config writes go through
`set`/`add`, kernel changes through `apply`/`hide_*`, and both are queued and
flushed only if the script finished cleanly. A user script runs only after you
approve that exact file, and a `.sh` from an older version is never executed.

The API table, the `meta{}` fields, the scratch rules, the per-stage budgets and
the `require_core` versioning are all in the **Scripts** document.

## Limits worth knowing

- No kernel module handling of any kind, by design. If your kernel lacks SUSFS, this module cannot help.
- `ksu_susfs` is never downloaded or replaced — an outdated binary is your responsibility.
- The status line in `module.prop` is throttled (uptime gate + interval + write-on-change). An empty or stale line right after boot is expected, not a bug.
- Documentation and UI strings are maintained in English and Simplified Chinese only; other locales fall back to English.

## Upgrading from 1.x / 2.0

The installer does the work; nothing has to be cleaned up by hand first.

1. **Snapshot first.** Before touching anything, a `pre-migrate:1.6.0` snapshot is written to `/data/adb/nesusfsm_backups`.
2. **Old shell scripts are moved out.** Every `/data/adb/nesusfsm/scripts/user/*.sh` goes to `scripts/legacy/` — kept, never executed.
   The module's own `nesusfsm_*.sh` are deleted. There is no shell runtime left in the Lua layout, and leaving them in place
   would only suggest they still run.
3. **Stage lists are rebuilt.** `scripts_postfs.txt` / `scripts_bootcompleted.txt` are regenerated from the bundled scripts
   in this package. Entries you added yourself survive as long as the file they name still exists; entries pointing at
   deleted files are dropped.
4. **Configs are untouched.** `config.txt` and the lists stay byte-for-byte as they were — choosing "keep my configs"
   during the install really does keep them. The only thing that changes is comments: the old ones move into `meta/`,
   the file itself keeps just the `#id` line.

To redo steps 2–3 without reinstalling, run it yourself (it is safe to repeat):

```sh
su -c 'nesusfsm --migrate'
```

**Rewriting the old scripts is on you.** `.sh` files are not executed and not translated: write what they did as `.lua`,
declare `stage`/`needs` in `meta{}`, drop it in `scripts/user/`, and approve it on the **User scripts** page.
What is callable and how: see the **Scripts** document.

If you had hand-edited a stage list to name a `.sh` file, that line disappears during the upgrade — that file cannot run any more.
