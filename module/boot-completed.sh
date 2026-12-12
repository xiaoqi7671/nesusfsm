#!/bin/sh
# NeSuSFSM - NewSuSFSManager
# late stage: mounts are settled, config writes are allowed again.
# heal first (a crash may have truncated something), then apply, then snapshot.
PATH=/data/adb/ksu/bin:$PATH
MODDIR="/data/adb/modules/nesusfsm"
PERSISTENT_DIR="/data/adb/nesusfsm"

. "$MODDIR/utils.sh"

set_boot_stage late

sh $MODDIR/nesusfsm.sh --self-heal

# apply late-stage susfs config now that mounts have settled
sh $MODDIR/nesusfsm.sh --stage-late

# the boot-completed list is run inside --stage-late itself

sh $MODDIR/nesusfsm.sh --backup boot-completed

# EOF
