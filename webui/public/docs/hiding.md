# NeSuSFSM — Hiding reference

Everything SUSFS can do is a call to `ksu_susfs`. This document says which call each config file maps to, when it has to run, and what it does and does not hide. NeSuSFSM adds no magic of its own — if a path is not hidden, the reason is almost always one of the notes below.

## `sus_paths.txt` → `add_sus_path`

- One path per line. Applied in the **late** stage (`boot-completed`).
- Only effective for **umounted processes with uid ≥ 10000**.
- One-time flag: it does not survive the path being deleted and recreated. For those paths use `sus_paths_loop.txt`.
- If the path has upper mounts, add the correct layer, otherwise the target process may still see it.
- Good for static, read-only paths: `/system/addon.d`, `/vendor/bin/install-recovery.sh`, `/sys/block/loop0`.

## `sus_paths_loop.txt` → `add_sus_path_loop`

- Re-flags the path as `SUS_PATH` **every time an app process is spawned by zygote** and is marked umounted.
- No existence check — only a non-empty-string check. A typo is silently useless, not an error.
- This is what you want for anything a tool recreates: `/sdcard/TWRP`, `/sdcard/MT2`, `/sdcard/AppManager`, `/data/local/tmp/*.jar`.
- **`/sdcard` caveat:** hiding works at kernel level regardless of who asks. If the owning process is not umounted (umount disabled for that uid in the manager), the flag has no effect. And everything under `/sdcard/Android/media/<pkg>` belongs to the media provider's uid, so hiding one such path can break an unrelated app that reads its own external media. Only do it if you have disabled umount for the relevant uid and accept the blast radius.
- Without HMA's vold app-data support, `/sdcard` paths are still reachable through the `/data/media/0` alias — add both forms.

## `sus_paths_wait.txt` → `add_sus_path_loop` watcher

- Same kernel call as `sus_paths_loop.txt`, but for paths that may not exist when boot finishes (for example an app's `Android/data/<pkg>` before the app has created it).
- NeSuSFSM checks these paths in the background: while missing it does nothing and keeps waiting; once created it calls `add_sus_path_loop`; if deleted and recreated it adds it again (dev:inode tracking catches a quick recreate between polls).
- `app_hide.txt` package sandbox dirs use the same watcher, including both `/data/media/0/Android/...` and `/sdcard/Android/...`.

## `sus_maps.txt` → `add_sus_map`

- One library path per line, hidden from `/proc/self/{maps,smaps,smaps_rollup,map_files,mem,pagemap}`.
- Does **not** hide anonymous memory, and does **not** hide inline/PLT hooks introduced by the library itself. An app with decent injection detection can still catch you.
- Best applied late, after the target may already be mounted. The path must have the same dev number as in the global mount namespace, otherwise the flag is invisible to the umounted process. To debug: `cat /proc/<pid>/maps | grep <path>` vs `cat /proc/1/mountinfo | grep <path>`; if the dev numbers differ, the path lives in another mount namespace and needs `nsenter` into it.

## `kstat_paths.txt` → `add_sus_kstat` / `update_sus_kstat`

- **Two-phase on purpose.** `add_sus_kstat` is staged in the **early** stage, before the path gets bind-mounted or overlaid; `update_sus_kstat` is committed in the **late** stage, after the mount happened, to fix up the changed `ino`/`dev` while keeping `size`/`blocks` consistent with the pre-mount stat.
- Typical use: a file you bind-mount over, e.g. a spoofed `/system/etc/hosts`.
- Use `update_sus_kstat_full_clone` (via a script) if you need the entire stat cloned rather than just the mount-relevant fields.

## `uname.txt` → `set_uname`

- `release=` and `version=` only; other fields are no longer used by the kernel interface.
- `default` keeps the real string.
- Applied **early**, because some daemons read `uname` before `boot-completed`.
- Get real values from your stock ROM: `uname -r`, `uname -v`.

## `open_redirect.txt` → `add_open_redirect`

- Format: `target_path redirected_path uid_scheme`.
- Schemes: `0` non-app processes (uid < 10000), `1` non-su processes with uid 0, `2` non-su processes, `3` umounted processes with uid ≥ 10000, `4` umounted processes including most init-spawned ones. `2`, `3` and `4` are broad — use with care.
- Both paths must already exist before adding, and SELinux permissions on both are **your** responsibility: clone the target's context onto the redirect target first.
- Example: `/system/etc/hosts /data/local/tmp/my_hosts 0`.

## `cmdline_or_bootconfig.txt` → `set_cmdline_or_bootconfig`

- The file's contents replace `/proc/cmdline` (non-GKI) or `/proc/bootconfig` (GKI) output wholesale.
- Populate by dumping the real file first (`cat /proc/bootconfig`), then edit the fields you want spoofed, e.g. `androidboot.verifiedbootstate = "green"`, `androidboot.vbmeta.device_state = "locked"`, and delete `androidboot.verifiedbooterror` / `androidboot.verifyerrorpart`.
- Applied **early**. Honest note: no mainstream detector currently reads these, so the practical value is low — the mechanism is there if you need it.

## `config.txt` toggles

| Key | Values | Applied |
| --- | --- | --- |
| `HIDE_SUS_MNTS_NON_SU` | `0`/`1` — hide all sus mounts from non-su processes | early, and again late |
| `ENABLE_LOG` | `0`/`1` — SUSFS kernel log | early |
| `ENABLE_AVC_LOG_SPOOFING` | `0`/`1` — report the su tcontext as `u:r:priv_app:s0:c512,c768` in AVC logs, defeating `su`-domain detection via `/proc/<pid>` | early |

`HIDE_SUS_MNTS_NON_SU=1` early is useful with ReZygisk without TreatWheel: it stops zygote from caching sus mounts in memory. Set it back to `0` late (or leave it on if you prefer).

## Ordering and the mount-hiding wrapper

The bundled scripts in the module's `scripts/` directory are `.lua` files with a
`meta{}` block at the top. They are read straight from the module dir, so an
update replaces them and no stale copy is left behind:

- early: `apply-cmdline-bootconfig`, `apply-kstat-add`, `apply-ksu-settings`, `apply-uname`
- late: `apply-mount-hiding`, `apply-props`, `apply-ksu-settings`, `apply-settings`, `apply-sus-maps`, `apply-sus-paths-loop`, `apply-sus-paths`, `cleanup-markers`

`apply-mount-hiding` walks `/proc/mounts`, collects every mount point under `/data/adb/modules/*`, and feeds them to `add_sus_path_loop` — that is how module overlays stop being visible as mounts. Because it depends on the mounts already existing, it can only work late.

## Quick diagnosis

- **Nothing is hidden.** Check `su -c 'nesusfsm --status'` for the susfs version and enabled features, then confirm the target process is umounted (`uid ≥ 10000`, umount not disabled for its uid).
- **A path disappears from the list after a while.** You used `sus_paths.txt` for something that gets recreated — move it to `sus_paths_loop.txt`.
- **One app broke after hiding.** You most likely hid an `/sdcard/Android/media/<pkg>` path that app actually reads. Remove it.
