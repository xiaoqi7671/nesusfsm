#!/bin/sh
# NeSuSFSM - NewSuSFSManager
# KernelSU hot-install hook (MODULE_HOT_RUN_SCRIPT).
#
# KernelSU swaps /data/adb/modules/nesusfsm for the new version, but it does
# not run post-fs-data.sh / service.sh and it does not stop anything the old
# version left running. The new files are live while the old maintenance loop
# is still ticking with old code, so this script takes over:
#   1. stop that loop
#   2. drop whatever a killed snapshot left behind
#   3. resync the cron schedules against the new file names
#   4. start the new loop
# Configs in /data/adb/nesusfsm are never touched by an install.

PATH=/data/adb/ksu/bin:$PATH
MODDIR="/data/adb/modules/nesusfsm"
PERSISTENT_DIR="/data/adb/nesusfsm"

. "$MODDIR/utils.sh"

# the installer shows this output and waits up to 30s, so nothing here blocks
find_loop() {
	ps -A -o pid,args 2>/dev/null |
		awk -v pat="$MODDIR/service.sh" 'index($0, pat) && $1 ~ /^[0-9]+$/ { print $1 }'
}

find_watcher() {
	ps -A -o pid,args 2>/dev/null |
		awk 'index($0, "nesusfsm.sh --watch-sus-paths") && $1 ~ /^[0-9]+$/ { print $1 }'
}

echo "[*] hot install: module files replaced, configs untouched"

old_pids=$(find_loop)
if [ -n "$old_pids" ]; then
	echo "[*] stopping the old maintenance loop: $(echo $old_pids)"
	kill $old_pids 2>/dev/null
	i=0
	while [ "$i" -lt 20 ]; do
		left=$(find_loop)
		[ -z "$left" ] && break
		sleep 0.2
		i=$((i + 1))
	done
	[ -n "$left" ] && kill -9 $left 2>/dev/null && echo "[!] old loop had to be killed"
fi

# the path watcher is a separate background process: stop the old one so the
# new service.sh starts it again with the new code and no duplicates remain
old_watchers=$(find_watcher)
if [ -n "$old_watchers" ]; then
	kill $old_watchers 2>/dev/null
	i=0
	while [ "$i" -lt 20 ]; do
		left=$(find_watcher)
		[ -z "$left" ] && break
		sleep 0.2
		i=$((i + 1))
	done
	[ -n "$left" ] && kill -9 $left 2>/dev/null
fi

# a TERM can land mid-snapshot: remove the half-written staging dir, and the
# lock the dead process can no longer release
clean_backup_leftovers 2>/dev/null || echo "[!] could not clean backup leftovers"
rmdir "$BACKUP_ROOT/.lock" 2>/dev/null

NESUSFSM_SRC_DIR="$MODDIR" WEBUI_QUIET=1 sh "$MODDIR/nesusfsm.sh" --migrate 2>&1 | while IFS= read -r l; do echo "    $l"; done

# a hot install copies the new payload over the old one: files the previous
# version had and this one does not are still there afterwards
WEBUI_QUIET=1 sh "$MODDIR/nesusfsm.sh" --sync-module 2>&1 | while IFS= read -r l; do echo "    $l"; done

WEBUI_QUIET=1 sh "$MODDIR/nesusfsm.sh" --sync-cron-scripts 2>&1 | while IFS= read -r l; do echo "    $l"; done

# the system is long up: no point in the boot settle delay
NESUSFSM_SKIP_SETTLE=1 sh "$MODDIR/service.sh" >/dev/null 2>&1 &

# starting it and it staying up are not the same thing: if the new loop dies
# right away (bad interpreter, missing binary) the module would look installed
# and do nothing until the next reboot, so say it here while the installer is
# still on screen instead of letting the user find out later.
i=0
while [ "$i" -lt 15 ]; do
	sleep 0.2
	[ -n "$(find_loop)" ] && break
	i=$((i + 1))
done

if [ -n "$(find_loop)" ]; then
	echo "[+] $MODDIR is running the new version"
else
	echo "[!] the new loop did not stay up: reboot to apply the update"
fi
echo "[*] press Action if this update changed how configs are applied"

# EOF
