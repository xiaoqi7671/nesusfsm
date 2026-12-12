#!/bin/sh

PATH=/data/adb/ksu/bin:$PATH
MODDIR="/data/adb/modules/nesusfsm"
PERSISTENT_DIR="/data/adb/nesusfsm"

. "$MODDIR/utils.sh"

banner

CONFIG_DIR="$PERSISTENT_DIR"
if [ -d "$CONFIG_DIR" ]; then
	[ -d "$CONFIG_DIR/scripts" ] && chmod -R 755 "$CONFIG_DIR/scripts" 2>/dev/null
fi

# the module action button = reapply everything, no downloads, no kernel work
export NO_BANNER=1
sh $MODDIR/nesusfsm.sh --reload

# EOF
