# NeSuSFSM — Backup & Restore

Your config directory lives on `/data/adb`, which is exactly where a crash, a full partition or a bad `sed -i` can destroy it. The backup subsystem exists because of one specific failure: **a file written during early boot gets interrupted, and what is left is a truncated or empty file** — often `module.prop` itself, which then shows up as a nameless grey module in the manager.

## Where snapshots live

`/data/adb/nesusfsm_backups` — deliberately **outside** `/data/adb/nesusfsm`. If the config dir is wiped, the snapshots survive.

- `snap-YYYYMMDD-HHMMSS.7z` — one archive per snapshot, written with the shipped `bin/7zr`
- The first entry inside is `MANIFEST` (time, reason, version, file count), plus a zero-byte `META_reason=<reason>` entry: 7z keeps its entry index at the end of the file, so listing reads the tail and never decompresses the payload
- `snap-YYYYMMDD-HHMMSS.meta` — reason, timestamp, file count
- `module.prop.keep` — cold copy of a known-good `module.prop`, rewritten only when `versionCode` changes
- `/data/adb/modules/nesusfsm/module.prop.baseline` — the file shipped with the module, last-resort recovery

## What is tracked

The 13 config files: `config.txt`, `sus_paths.txt`, `sus_paths_loop.txt`, `sus_paths_wait.txt`, `app_hide.txt`, `sus_maps.txt`, `kstat_paths.txt`, `open_redirect.txt`, `uname.txt`, `cmdline_or_bootconfig.txt`, `scripts_postfs.txt`, `scripts_bootcompleted.txt`, `scripts_cron.txt`. Scripts in `scripts/` are not tracked — they are your code, keep them in git.

## Retention

Set in `config.txt`, all on by default:

| Key | Default | Meaning |
| --- | --- | --- |
| `ENABLE_AUTO_BACKUP` | `1` | Timer snapshots on/off |
| `AUTO_BACKUP_INTERVAL` | `1800` | Seconds between timer snapshots (skipped when nothing changed) |
| `BACKUP_MIN_INTERVAL` | `300` | Minimum gap between two *automatic* snapshots; manual `--backup` always runs |
| `KEEP_BACKUPS` | `12` | Maximum number of snapshots, oldest pruned first |
| `BACKUP_MAX_AGE_DAYS` | `7` | Snapshots older than this are deleted |
| `BACKUP_MAX_MB` | `20` | Hard cap on the whole backup directory |

Compression uses whatever the device already has — `busybox tar`, then `toybox tar`/system `tar`, falling back to a plain directory snapshot if neither exists. Nothing is downloaded.

## Boot-stage protection

Snapshots and status writes are refused while `boot_stage=early`, i.e. during `post-fs-data`. That is the window where writing to `/data/adb` is most likely to be interrupted, and it is also the window where a snapshot would capture half-applied state. The stage is set to `early` by `post-fs-data.sh`, to `late` by `boot-completed.sh`, with `service.sh` as a fallback. Outside boot, the CLI runs with `late` and is unrestricted.

## Doing it manually

```sh
su -c 'nesusfsm --backup before-editing'   # snapshot now, reason is free text
su -c 'nesusfsm --backups'                 # list: name, reason, time, size
su -c 'nesusfsm --backups-json'            # same, machine readable
su -c 'nesusfsm --restore latest'          # restore the newest snapshot
su -c 'nesusfsm --restore snap-20261211-194825'
su -c 'nesusfsm --self-heal'               # only fill in what is missing or 0 bytes
```

`--restore` extracts over the config dir and **takes a snapshot of the current state first**, named `pre-restore:<snapshot>` — a restore can itself be undone by restoring that entry. Snapshot, restore and self-heal all serialise on a lock directory (`/data/adb/nesusfsm_backups/.lock`), so a WebUI save and the service timer cannot prune each other's work; a lock left behind by a killed process is taken over after 5 seconds. It does **not** re-apply anything to the kernel — after restoring, run `su -c 'nesusfsm --reload'` if you want the restored config live immediately.

`--self-heal` only touches files that are **missing or zero bytes**; any file with content is left alone. On disk, "deleted on purpose" and "lost in a crash" look identical, so if you genuinely want an empty config, keep a comment line in it rather than leaving it at 0 bytes.

## The Backup page in the WebUI

Fifth tab, everything on one screen:

**Overview blocks** — snapshot count, total size on disk, retention policy (`12 · 7d · 20MB`), auto-backup state and interval, current boot stage (red warning when it is `early`, because nothing can be written then), and whether the `module.prop` cold copy is intact, plus the newest snapshot with its reason.

**Snapshot list** — newest first, `latest` badge on the top entry, each row shows reason, time and size, with a **Restore** button. Restore asks for confirmation and reloads the page state afterwards.

**Actions** — *Backup now*, *Self-heal*, *Refresh*. Backup now runs with reason `webui:manual`, so manual snapshots are distinguishable from timer ones (`auto:*`) in the list.

Leftover `.stage.*` / `.restore.*` / `.heal.*` directories from a killed run are swept before every snapshot — they are invisible to the retention list but would otherwise count against `BACKUP_MAX_MB`.

The page talks to the CLI through `--backup-status-json` and `--backups-json` instead of scraping log text, so a wording change in the CLI cannot break the UI. Both commands are guaranteed to print nothing but JSON on stdout — the ASCII banner is suppressed for those two modes.

## Recovering a module that "lost its description"

Symptom: the manager lists the module with no name/description, or an empty `module.prop`.

1. The module's own `post-fs-data.sh` already calls the heal path — if `module.prop` is missing, zero bytes, or missing any of `id/name/version/versionCode/author/description`, it is rebuilt from `module.prop.keep` or `module.prop.baseline`.
2. If the manager still shows it broken, run `su -c 'nesusfsm --self-heal'` and refresh the manager.
3. Worst case, the config dir is gone too: flash the zip again (it reinstalls the module files but leaves `/data/adb/nesusfsm` alone unless you wipe it), then `--restore latest`.
