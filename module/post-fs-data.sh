#!/bin/sh
# NeSuSFSM - NewSuSFSManager
# early stage: apply kernel-side config only. No file writes here, no backups,
# no status writes - this runs while the system is still mounting.
PATH=/data/adb/ksu/bin:$PATH
MODDIR="/data/adb/modules/nesusfsm"
PERSISTENT_DIR="/data/adb/nesusfsm"

. "$MODDIR/utils.sh"

NESUSFSM_EARLY=1
export NESUSFSM_EARLY

# hard marker: while this says "early" the status updater is not allowed to
# rewrite module.prop at all
set_boot_stage early

check_susfs_tool || echo "NeSuSFSM: ksu_susfs missing, early stage may be partial" >> /dev/kmsg

# a shell script from 1.5.x must never sit in scripts/ looking runnable, and
# an install that was interrupted before its migration has to heal here
WEBUI_QUIET=1 sh $MODDIR/nesusfsm.sh --purge-legacy

sh $MODDIR/nesusfsm.sh --stage-early

# the post-fs-data list is run inside --stage-early itself

# EOF
