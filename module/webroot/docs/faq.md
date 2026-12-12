# NeSuSFSM — FAQ

**Does this module include a kernel module?**
No, by design. No `.ko`, no download, no `insmod`, nothing loaded at boot. It only calls the `ksu_susfs` binary your kernel provides.

**It says `ksu_susfs not found`.**
Get the binary yourself and put it at `/data/adb/ksu/bin/ksu_susfs`, then `chmod 755`. It normally comes with a SUSFS-enabled kernel build or its release archive. NeSuSFSM not downloading it is deliberate: a manager guessing your kernel's ABI is how people end up with a mismatch and a bootloop.

**The module shows up with no name or description.**
`module.prop` is missing, empty, or truncated. The heal path runs at `post-fs-data` automatically and rebuilds it from `module.prop.keep` / `module.prop.baseline`. If the manager still looks wrong, `su -c 'nesusfsm --self-heal'` and refresh the manager. The root cause was writing to `module.prop` too often during boot; that write path is now gated by uptime, interval and change detection.

**The status line is stale or empty right after boot.**
Expected. Status writes are refused during the early stage and until uptime reaches `STATUS_MIN_UPTIME` (default 120 s), then throttled to `STATUS_UPDATE_INTERVAL` (default 600 s), and skipped when the text would not change. Lower both if you want faster updates and accept more disk writes.

**I edited a config, nothing changed.**
Editing only writes the file and takes a snapshot. Apply it with `su -c 'nesusfsm --reload'` (late stage, no reboot) or reboot. The WebUI editors call `--reload` for their own page where it matters.

**Do I need to reboot after every change?**
No, unless the change belongs to the early stage: `uname`, `cmdline_or_bootconfig`, `kstat` staging and early toggles are read at `post-fs-data`, which only runs at boot. Everything late-stage can be replayed with `--reload`.

**A path is hidden, then it comes back.**
`sus_paths.txt` is a one-time flag and is lost when the path is deleted and recreated. Use `sus_paths_loop.txt`, which re-flags the path every time zygote spawns an app.

**Hiding doesn't work for a `/sdcard/Android/media/<pkg>` path.**
Everything under that tree has the media provider's uid. If that process is not umounted in your manager, `sus_path` has no effect there. And since hiding is unconditional at kernel level, it can break an unrelated app that reads its own media files through the same path. Disable umount for the relevant uid only if you accept that.

**Cron never fires.**
`--sync-cron-scripts` needs `busybox` (`busybox crond`). Without it the sync returns "scheduling unavailable". Also check the script name in `scripts_cron.txt` matches a file in `/data/adb/nesusfsm/scripts` — missing scripts are skipped, not created. Cron output is appended to `/data/adb/nesusfsm/cron.log`.

**Where are my snapshots?**
`/data/adb/nesusfsm_backups`, outside the config dir on purpose. Restore with `--restore latest` or from the Backup tab. See the *Backup* document for retention.

**Bootloop after installing.**
Disable the module from the manager's safe mode / volume-key path first. Then inspect `/data/adb/nesusfsm/config.txt` and the lists — a malformed `open_redirect.txt` or `cmdline_or_bootconfig.txt` is the usual suspect. Nothing in this module loads code into the kernel, so a bootloop means a bad argument to `ksu_susfs`, not a broken kernel image.

**Can I use it with Magisk?**
Designed for KernelSU and its forks. It relies on `/data/adb/ksu/bin`, the KernelSU WebUI, and a SUSFS kernel — Magisk has none of that.

**Which languages are supported?**
English and Simplified Chinese. Other locales exist as placeholders and fall back to English. UI strings live in `webui/public/locales/strings/`, documentation in `webui/docs/` — see the translation document.

**Why is the documentation bundled instead of fetched?**
The UI reads the Markdown from files inside the module, so opening a document works offline, instantly, and never depends on GitHub being reachable from your phone.

**How do I report a bug?**
Include: kernel + SUSFS version (`nesusfsm --status`), root manager, the exact command or UI action, and the relevant part of `/data/adb/nesusfsm/cron.log` or the WebUI output. If a config is involved, attach the snapshot name (`--backups`) rather than the file contents only.
