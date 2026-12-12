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
| `/data/adb/modules/nesusfsm` | The module itself (scripts + built WebUI in `webroot/`) |
| `/data/adb/nesusfsm` | **Your config directory** — the only place you edit |
| `/data/adb/nesusfsm/scripts/user` | Your scripts — `.lua` only, shell is not executed any more |
| `/data/adb/nesusfsm/scripts/scratch` | Script scratch areas: `priv/<scope>/<id>/` per script, `shared/` for the run |
| `/data/adb/nesusfsm/scripts/legacy` | Old `.sh` files kept from before 1.6.0. Never executed |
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

## Config files

All of them live in `/data/adb/nesusfsm` and are plain text, one entry per line, `#` for comments.

| File | Purpose | Applied |
| --- | --- | --- |
| `config.txt` | `KEY=VALUE` toggles: mount hiding, logging, AVC spoofing, backup and status tuning | early + late |
| `sus_paths.txt` | Paths hidden with `add_sus_path` (static paths) | late |
| `sus_paths_loop.txt` | Paths re-flagged with `add_sus_path_loop` on every app spawn (paths that get recreated) | late |
| `sus_maps.txt` | Library paths hidden from `/proc/<pid>/maps` via `add_sus_map` | late |
| `kstat_paths.txt` | Paths whose `stat` is spoofed: staged `add_sus_kstat` early, committed `update_sus_kstat` late | early + late |
| `uname.txt` | `release=` / `version=` spoofed for all processes (`default` keeps the real value) | early |
| `open_redirect.txt` | `target redirected uid_scheme` entries for `add_open_redirect` | late |
| `cmdline_or_bootconfig.txt` | Replacement content for `/proc/cmdline` or `/proc/bootconfig` | early |
| `scripts_postfs.txt` | Script names to run in the early stage | early |
| `scripts_bootcompleted.txt` | Script names to run in the late stage | late |
| `scripts_cron.txt` | `min hour dom mon dow script.sh` schedule lines | cron |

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
- **UserHub** — your scripts: create, edit, import, run, and set boot/cron flags.
- **Backup** — snapshots, restore, self-heal, retention. See the *Backup* document.
- **More** — language, documentation, about.

Every editor writes atomically (`file.tmp` then `mv`) and takes a snapshot after saving, so a half-written config can always be rolled back.

## Typical tasks

**Hide a path that gets recreated** (TWRP folder, a tool dir): put it in `sus_paths_loop.txt`, not `sus_paths.txt` — `add_sus_path` is a one-time flag and is lost when the path is deleted and created again.

**Spoof the kernel release**: edit `uname.txt`, then `su -c 'nesusfsm --reload'`. `release=`/`version=` only; run `uname -r`/`uname -v` on your stock ROM for real values.

**Run something at boot**: drop a `.sh` into `/data/adb/nesusfsm/scripts`, add its name to `scripts_postfs.txt` or `scripts_bootcompleted.txt`. Scripts may carry `#title=`, `#author=`, `#desc=` headers, which the UserHub list shows.

**Periodic job**: add `*/30 * * * * my-job.sh` to `scripts_cron.txt`, then `su -c 'nesusfsm --sync-cron-scripts'`. Requires busybox; output goes to `/data/adb/nesusfsm/cron.log`.

## Scripts

A script is a `.lua` file. It is not run by the system shell: the bundled Lua
5.4.9 starts a host that hands it a small whitelist of functions and nothing
else. No `io`, no `os.execute`, no `require`, no `load`, no `debug` — a script
that asks for them fails immediately instead of doing something clever.

What a script gets:

| Call | What it does | Touches |
| --- | --- | --- |
| `get(key[, default])` | read a `config.txt` value | nothing |
| `set(key, value)` | write one `config.txt` value | config dir |
| `add(list, value)` | append to a config list, deduped | config dir |
| `apply(cmd, ...)` | raw `ksu_susfs` call | kernel only |
| `hide_path` / `hide_path_loop` / `hide_map` / `kstat` / `open_redirect` / `set_uname` / `hide_mnts` / `enable_log` / `avc_spoof` | named wrappers for the calls above | kernel only |
| `set_cmdline_text(text)` | stage text and hand it to `set_cmdline_or_bootconfig` | kernel only |
| `read` / `exists` / `list` / `find` / `prop` | read-only lookups | nothing |
| `remove(path)` | delete, **only** under `/storage`, `/sdcard`, `/data/media`, `/data/local/tmp`, `/dev` | shared storage |
| `save` / `recall` / `files` | private scratch of this script | `scripts/scratch/priv/...` |
| `publish` / `fetch` / `shared_files` | shared scratch of the current run | `scripts/scratch/shared` |

Kernel and config calls are **queued and flushed only when the script finished
cleanly**. A script that dies halfway changes nothing: you cannot end up with
half a list applied.

### Approval

A user script does not run until you approve that exact file. The WebUI shows
the static review first — every call it can make, with line numbers and literal
arguments — and the approval is stored with the file's md5. Edit one line and
the approval is gone, the script goes back to "needs approval".

Shipped scripts (the five bundled ones) are reviewed in the repository and need
no approval. They only push values to the kernel; none of them writes a config
list, so the "machine generated" lists never end up in your config dir.

### Scratch areas

| Area | Path | Lifetime |
| --- | --- | --- |
| Private | `scripts/scratch/priv/<scope>/<script id>/` | wiped at the start of every run unless the script itself declares `scratch = "persist"` in its `meta{}` block |
| Public | `scripts/scratch/shared/` | always a single run: created empty at the start, removed at the end |

The directory name comes from the script id, never from the script itself. The
lifetime is decided by the **script author**, in the script:

```lua
meta{ name = "My thing", scratch = "persist" }   -- keep it, everything else wipes
```

There is no user-facing switch for this: the person writing the script is the
only one who knows what it stores there. The review report shows the declared
policy before you approve the script.

### Limits

| Stage | Budget |
| --- | --- |
| post-fs-data (early) | 10 s |
| boot-completed | 60 s |
| cron / manual | 120 s |

Memory is capped at 24 MB per run. Hitting either one aborts the script with
nothing applied.

## Limits worth knowing

- No kernel module handling of any kind, by design. If your kernel lacks SUSFS, this module cannot help.
- `ksu_susfs` is never downloaded or replaced — an outdated binary is your responsibility.
- The status line in `module.prop` is throttled (uptime gate + interval + write-on-change). An empty or stale line right after boot is expected, not a bug.
- Documentation and UI strings are maintained in English and Simplified Chinese only; other locales fall back to English.
