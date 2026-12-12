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

# a TERM can land mid-snapshot: remove the half-written staging dir, and the
# lock the dead process can no longer release
clean_backup_leftovers
rmdir "$BACKUP_ROOT/.lock" 2>/dev/null

NESUSFSM_SRC_DIR="$MODDIR" WEBUI_QUIET=1 sh "$MODDIR/nesusfsm.sh" --migrate 2>&1 | while IFS= read -r l; do echo "    $l"; done

WEBUI_QUIET=1 sh "$MODDIR/nesusfsm.sh" --sync-cron-scripts 2>&1 | while IFS= read -r l; do echo "    $l"; done

# the system is long up: no point in the boot settle delay
NESUSFSM_SKIP_SETTLE=1 sh "$MODDIR/service.sh" >/dev/null 2>&1 &

echo "[+] $MODDIR is running the new version"
echo "[*] press Action if this update changed how configs are applied"

# EOF
