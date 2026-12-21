# NeSuSFSM — NewSuSFSManager

<p>
  <img src="https://img.shields.io/badge/AI--assisted-Doubao%20Work-6B5CE7" alt="AI-assisted">
  <img src="https://img.shields.io/badge/Model-DeepSeek%204.1%201214-4D6BFE" alt="DeepSeek 4.1 1214">
  <img src="https://img.shields.io/badge/License-GPL--3.0--only-555" alt="GPL-3.0-only">
</p>

> [!NOTE]
> **AI 声明 / AI assistance notice:** 本仓库的部分改动由豆包工作（Doubao Work）中的 **DeepSeek 4.1 1214** 模型辅助完成；所有改动均经维护者审核后提交。

A KernelSU module + WebUI that manages SuSFS **configuration only**.

`nesusfsm` is derived from [ReSuSFS](https://github.com/ahmed-alnassif/ReSuSFS) by
[Ahmed Al-Nassif](https://github.com/ahmed-alnassif), stripped down to a pure manager:

- **no kernel module**, no `.ko` download, no `insmod` / `rmmod`, no boot-time loading
- **no kernel patching**, it never tries to give a non-SuSFS kernel SuSFS support
- it assumes your kernel already exposes SuSFS (`CONFIG_KSU_SUSFS=y`) and that
  `ksu_susfs` exists — typically provided by the manager you already use

If your setup crashes on boot with a `susfs_guard_lkm`, that whole code path is gone here.
This module can only read/write SuSFS config through the `ksu_susfs` userspace binary.

## Why

If you already have built-in SuSFS, you usually get three problems:

1. a path that disappears and comes back is detected again — this module keeps
   `sus_paths_loop.txt` (`add_sus_path_loop`), which re-flags the path every time a
   process is spawned
2. there is no way to reapply everything without rebooting — `nesusfsm --reload`
   (and the module Action button) does exactly that
3. scripts run in a whitelist sandbox — UserHub imports `.lua` files, each one needs
   at `post-fs-data`, at `boot-completed`, or on a cron schedule

## Requirements

- KernelSU (or a fork that provides KernelSU's module and `ksu_susfs` interfaces)
- kernel with `CONFIG_KSU_SUSFS=y`
- `ksu_susfs` in `/data/adb/ksu/bin/` (from your kernel/manager build)
- Android 10+ (`androidMinApi: 29`)
- `busybox` for cron scheduling; everything else works with toybox `awk`/`tar`

Nothing is downloaded, ever. There is no network code left in this module: if
`ksu_susfs` is missing you get a warning and a pointer to put the file there
yourself (`chmod 755`). The module will not fetch it for you.

## Install

1. Flash the zip in KernelSU Manager
2. Reboot — first install only
3. Check status: `nesusfsm --status`, or open the WebUI

Existing configs in `/data/adb/nesusfsm/` are never overwritten silently: on an
update the installer keeps them unless you hold **volume down** within 6 seconds
and then confirm with **volume up**. Doing nothing keeps your configs and never
aborts the install.

### Updates do not need a reboot

This module has nothing that only a boot can apply — no `system/`, no
`system.prop`, no `initrc`, no `preinit`. On KernelSU with hot install support
the installer therefore asks for `MODULE_HOT_INSTALL_REQUEST`, the new files
replace `/data/adb/modules/nesusfsm` live, and `hotinstall.sh` stops the old
maintenance loop, resyncs the cron schedules and starts the new one. The manager
shows no reboot prompt.

It still asks for one when a reboot is genuinely implied: a **first install**
(nothing is running yet) or a **MAJOR** version bump (the release step allowed to
change configs, paths or the boot contract). On an older KernelSU without hot
install the update falls back to the classic staged install and the prompt says
why.

## Config files

All live under `/data/adb/nesusfsm/`. Missing or empty means "nothing to apply".

| File | What it does |
|---|---|
| `sus_paths.txt` | hide static / read-only paths |
| `sus_paths_loop.txt` | hide paths that keep getting recreated |
| `sus_maps.txt` | hide mapped library files |
| `kstat_paths.txt` | spoof file stat for bind-mounted paths |
| `open_redirect.txt` | redirect a path to another path |
| `uname.txt` | spoof kernel release / version |
| `cmdline_or_bootconfig.txt` | spoof `/proc/cmdline` or `/proc/bootconfig` |
| `config.txt` | kernel flags: mount hiding, logging, avc spoofing |
| `scripts/` | UserHub scripts |
| `scripts_postfs.txt` | scripts to run at post-fs-data |
| `scripts_bootcompleted.txt` | scripts to run at boot-completed |
| `scripts_cron.txt` | scheduled scripts and their cron expressions |
| `cron.log` | start / end / exit code of every scheduled run |

## Crash safety: backups and atomic writes

Every file this module reads or rewrites is treated as unsafe storage — a crash,
a truncated write, or a wiped data dir is expected, not exceptional.

- **The status updater cannot run during early boot.** `post-fs-data` writes a
  `boot_stage=early` marker; while it is set, `--status-report` refuses even with
  `--force`. `boot-completed` flips it to `late`, and the background service also
  flips it as a fallback. On top of that, nothing is written before
  `sys.boot_completed` + `STATUS_MIN_UPTIME` (default 120s).
- **`module.prop` has a cold copy** at `/data/adb/nesusfsm_backups/module.prop.keep`.
  It is written **only when `versionCode` changes** — never by the status loop — so
  it stays a clean copy. If `module.prop` loses everything but a description line
  (or ends up empty), `--self-heal` and every status write first restore it from
  that copy, then fall back to `module.prop.baseline` inside the module dir.
- **Snapshots go outside the config dir**: `/data/adb/nesusfsm_backups/snap-<time>.tar.gz`.
  If `/data/adb/nesusfsm` is destroyed, the snapshots survive it. Compression uses
  the tar+gzip Android already ships (toybox), or busybox from KernelSU; if neither
  exists it falls back to a plain directory snapshot.
- **A snapshot is taken after every config change** (WebUI save, `--apply-*` append,
  toggle change, `uname` change) and **on a timer** (`AUTO_BACKUP_INTERVAL`, default
  1800s). Timer snapshots are skipped when the fingerprint is unchanged, and never
  more often than `BACKUP_MIN_INTERVAL` (default 300s).
- **Retention is bounded**: `KEEP_BACKUPS` (12) snapshots, `BACKUP_MAX_AGE_DAYS` (7)
  days, and a hard cap of `BACKUP_MAX_MB` (20) MB. Oldest are pruned first.
- **`--self-heal` restores what a crash ate**: any tracked file that vanished or was
  left at 0 bytes is copied back from the latest snapshot. Runs at boot-completed and
  from the 30s service tick.
- **Every write is atomic**: temp file + `mv` (rename), also for WebUI saves. No
  `cat > file` on a live config.

```sh
nesusfsm --backups                  # list snapshots + retention limits
nesusfsm --backup before-tweak      # snapshot right now
nesusfsm --restore latest           # roll the config dir back
nesusfsm --self-heal                # restore missing / truncated files
```

## CLI

`nesusfsm <flag>` — the module installs a symlink at `/data/adb/ksu/bin/nesusfsm`.

```
 --reload                              reapply every config now, no reboot
 --action                              full apply (early + late stage)
 --stage-early                         post-fs-data stage only
 --stage-late                          boot-completed stage only
 --status                              kernel / tool / version / feature report
 --status-report [force]               refresh the module.prop status line

 --apply-sus-paths [file]              add_sus_path from list
 --apply-sus-paths-loop [file]         add_sus_path_loop from list
 --apply-sus-maps [file]               add_sus_map from list
 --apply-kstat-add [file]              stage add_sus_kstat from list
 --apply-kstat-update [file]           commit update_sus_kstat from list
 --apply-open-redirect [file]          add_open_redirect from list
 --apply-uname [file]                  set_uname from config
 --apply-cmdline-bootconfig [file]     set_cmdline_or_bootconfig from file
 --apply-toggles <early|late> [file]   apply config.txt toggles
 --run-script <file.lua>               run a user script (approval required)
 --run-postfs-scripts                  run scripts flagged for post-fs-data
 --run-bootcompleted-scripts           run scripts flagged for boot-completed
 --sync-cron-scripts                   rebuild the cron schedule

 --backup [reason]                     snapshot every tracked file now
 --backups                             list snapshots
 --restore [snap|latest]               restore a snapshot
 --self-heal                           restore missing / truncated files
```

Every `--apply-*` flag takes an optional file: passing one appends its contents into
the default config (deduplicated, comments kept), then applies the merged list.

```sh
nesusfsm --apply-sus-paths-loop /sdcard/my_paths.txt
nesusfsm --reload
```

## WebUI

Open the module page in KernelSU Manager. Home / SUSFS / UserHub / Backup / More:

- live status, per-feature entry counts, enabled script count
- full-screen editor for every config file and user script
- toggle switches for the kernel flags
- UserHub: create, import, edit, run, tag, search scripts; toggle them for
  `post-fs-data` / `boot-completed`; schedule them without writing cron syntax
- Backup: snapshot list with restore, self-heal and retention, all driven by
  `--backups-json` / `--backup-status-json` instead of scraping log text
- Action button / FAB = `nesusfsm --reload`, secondary FAB = snapshot now

## Documentation

- `MAINTAINING.md` — the maintenance handbook: three-layer data model, where every
  file lives, the snapshot subsystem, the debugging playbook, and the designs
  that were tried and rejected. Read it before changing anything.
- `VERSIONING.md` — version and core-API numbering rules.
- `CHANGELOG.md` — what changed in each release and why.

The in-app documents live in `public/docs/` and are fetched on demand, so
opening one document does not load the others and nothing is bundled into the
initial payload. English and Simplified Chinese editions ship side by side
(`usage.md` / `usage_zh-CN.md`, and the same for `hiding`, `backup`, `faq`,
`localize`). Adding a language means adding `<name>_<lang>.md` and extending the
resolver in `webui/utils/docs.js`.

## Versioning

Two fields in `module.prop`, one derived from the other:

```
version=v1.4.0        # MAJOR.MINOR.PATCH, what a human reads
versionCode=10400     # MAJOR*10000 + MINOR*100 + PATCH, what the manager compares
```

- **MAJOR** — something that can invalidate an existing setup: config format,
  paths, the boot-stage contract
- **MINOR** — a batch of features or fixes that keeps working with your configs
- **PATCH** — a single fix

`local-build.sh` refuses to build if the two disagree, so a forgotten bump cannot
ship. Releases are git tags:

```sh
git tag -a v1.4.0 -m "v1.4.0"
./local-build.sh          # -> build/nesusfsm_v1.4.0.zip
```

## Build

```sh
./local-build.sh              # build + package
./local-build.sh --force      # ignore both caches
./local-build.sh --skip-webui # package module/ as-is
./local-build.sh --clean      # drop node_modules + caches
```

The WebUI is built in place: `webui/` compiles straight into `module/webroot`, so
`pnpm`'s `node_modules` is cached in `webui/` instead of being reinstalled into a
throwaway build dir on every run. Two fingerprints in `.build-cache/` decide what
to skip:

- `deps.md5` — `package.json` + `pnpm-lock.yaml` unchanged → no `pnpm install`
- `webroot.md5` — no change under `webui/` → no `vite build` at all

The output is `build/nesusfsm_<version>.zip`, taken from `module/` (which
already contains `webroot/`). Nothing in `webui/` is modified except its own
`node_modules`.

## What changed vs upstream ReSuSFS

Removed:

- `get_susfs_guard_lkm` / `download_susfs_guard_lkm` / `load_susfs_lkm` and the
  `SUSFS_LKM` storage directory
- `insmod` / `rmmod` / `susfs_insmod` calls, per-boot LKM loading, KMI detection
- forced `ksu_susfs` download at install and on Action (`|| exit 1` hard failure)
- self-updating `updateJson` (it pointed at the upstream repo and would have replaced
  this module with upstream builds)
- upstream CI / funding / community links
- the 5-second `module.prop` rewrite loop in `service.sh`

Kept and adjusted:

- the whole config pipeline (`--stage-early`, `--stage-late`, `--apply-*`)
- `sus_paths_loop`, UserHub + cron, backup/restore, WebUI, translations
- `customize.sh` rewritten with portable key detection (no process substitution under
  mksh/ash), and it is non-fatal when `ksu_susfs` is missing
- `uninstall.sh` no longer deletes the shared `/data/adb/ksu/bin/ksu_susfs` binary
- status writes are gated on boot settling, throttled, and skipped when unchanged

Added:

- snapshot / restore / self-heal with snapshots outside the config dir
- atomic writes everywhere, including the WebUI editor and toggle save
- `--status-report [force]` so a manual refresh can bypass the throttle

## Credits

- [ReSuSFS](https://github.com/ahmed-alnassif/ReSuSFS) by
  [Ahmed Al-Nassif](https://github.com/ahmed-alnassif) — the base this fork comes from
- [SuSFS](https://gitlab.com/simonpunk/susfs4ksu) by simonpunk
- WebUI built on top of [bindhosts](https://github.com/bindhosts/bindhosts)

## License

GPL-3.0-only, same as upstream. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
