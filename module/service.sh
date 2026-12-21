#!/bin/sh
# NeSuSFSM - NewSuSFSManager
# Background maintenance: no file is written during boot, and nothing is
# rewritten on a tight loop. One 30s tick drives both the status line and the
# periodic snapshot.
PATH=/data/adb/ap/bin:/data/adb/ksu/bin:/data/adb/magisk:$PATH
MODDIR="/data/adb/modules/nesusfsm"
PERSISTENT_DIR="/data/adb/nesusfsm"

. "$MODDIR/utils.sh"

while [ "$(getprop sys.boot_completed)" != "1" ]; do
	sleep 5
done

# if boot-completed never fired, unblock the status updater here
[ "$(boot_stage)" = "early" ] && set_boot_stage late

# watch sus_paths_wait.txt + root-app sandbox dirs: paths that do not exist yet
# are retried, and a path that is deleted and recreated is hidden again. starts
# before the settle delay so dirs created right after boot are not missed.
( sh "$MODDIR/nesusfsm.sh" --watch-sus-paths >/dev/null 2>&1 ) &

# the shell-layout sweep is not a disk-hungry job and it decides what the rest
# of the boot sees, so it runs before the settle delay instead of two minutes in
sh "$MODDIR/nesusfsm.sh" --sync-module  >/dev/null 2>&1
# the answer is recorded by the CLI itself: service.sh is not one of the two
# writers allowed to touch the config dir, and that gate is worth keeping
sh "$MODDIR/nesusfsm.sh" --verify --record >/dev/null 2>&1
sh "$MODDIR/nesusfsm.sh" --purge-legacy >/dev/null 2>&1

# let the system settle before the first disk touch; a hot install clears this,
# the system is already past boot and there is nothing to wait for
[ "${NESUSFSM_SKIP_SETTLE:-0}" = "1" ] || sleep "$(cfg_get STATUS_MIN_UPTIME 120)"

sh "$MODDIR/nesusfsm.sh" --self-heal >/dev/null 2>&1
sh "$MODDIR/nesusfsm.sh" --backup boot >/dev/null 2>&1
sh "$MODDIR/nesusfsm.sh" --status-report force >/dev/null 2>&1

(
	st=0
	bt=0
	while true; do
		sleep 30
		st=$((st + 30))
		bt=$((bt + 30))

		# re-read every tick: changing the interval in the WebUI must not
		# require a reboot to take effect
		STATUS_IV=$(cfg_get STATUS_UPDATE_INTERVAL 600)
		BACKUP_IV=$(cfg_get AUTO_BACKUP_INTERVAL 1800)

		[ "$STATUS_IV" -ge 30 ] 2>/dev/null || STATUS_IV=600
		[ "$BACKUP_IV" -ge 60 ] 2>/dev/null || BACKUP_IV=1800

		if [ "$st" -ge "$STATUS_IV" ]; then
			st=0
			sh "$MODDIR/nesusfsm.sh" --status-report >/dev/null 2>&1
		fi

		if [ "$bt" -ge "$BACKUP_IV" ]; then
			bt=0
			[ "$(cfg_get ENABLE_AUTO_BACKUP 1)" = "1" ] &&
				sh "$MODDIR/nesusfsm.sh" --backup-auto auto >/dev/null 2>&1
		fi
	done
) &

# EOF
