#!/bin/sh
# only remove what this module created - never the shared ksu_susfs binary,
# which belongs to the kernel-side SUSFS setup / your own manager
# the scheduler this module started has to die with it: its crontab points at
# scripts that are about to be unreachable
pkill -f "busybox crond -bc /data/adb/nesusfsm/crontabs" 2>/dev/null
pkill -f "nesusfsm.sh --watch-sus-paths" 2>/dev/null

rm -f /data/adb/ksu/bin/nesusfsm
rm -f /data/local/tmp/.nesusfsm_key

# user configs in /data/adb/nesusfsm are intentionally left in place

# EOF
