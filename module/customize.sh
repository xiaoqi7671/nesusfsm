#!/bin/sh

DEST_BIN_DIR=/data/adb/ksu/bin
PERSISTENT_DIR=/data/adb/nesusfsm

. "$MODPATH/utils.sh"

banner "$MODPATH"

ui_print "[%] customize.sh "

# Script layout comes FIRST, before a single file is seeded: whatever 1.5.x
# left in /data/adb/nesusfsm/scripts has to be gone (or parked in legacy/)
# before the installer starts copying defaults around. The library is taken
# from the freshly unpacked module, not from the installed one, so this works
# on a clean device and on a half-broken install alike.
NESUSFSM_LIB="$MODPATH/utils.sh" NESUSFSM_SRC_DIR="$MODPATH" \
	sh "$MODPATH/nesusfsm.sh" --migrate 2>&1 | while IFS= read -r l; do ui_print "    $l"; done

# volume-key prompt, portable on purpose (mksh/ash have no process substitution)
# detect_key_press [up|down] -> 0 only when that exact key was pressed
detect_key_press() {
	_want="${1:-up}"
	timeout_seconds=6
	key_log=/data/local/tmp/.nesusfsm_key
	rm -f "$key_log"

	( timeout "$timeout_seconds" getevent -ql >"$key_log" 2>/dev/null ) &
	key_pid=$!

	waited=0
	while [ "$waited" -lt $((timeout_seconds * 10)) ]; do
		grep -q "KEY_VOLUME" "$key_log" 2>/dev/null && break
		sleep 0.1 2>/dev/null || sleep 1
		waited=$((waited + 1))
	done

	kill "$key_pid" 2>/dev/null
	wait "$key_pid" 2>/dev/null

	key_line=$(grep -m1 "KEY_VOLUME" "$key_log" 2>/dev/null)
	rm -f "$key_log"

	if [ -z "$key_line" ]; then
		ui_print "[!] No key pressed within ${timeout_seconds}s"
		return 1
	fi

	case "$_want" in
		down) case "$key_line" in *KEY_VOLUMEDOWN*) return 0 ;; *) return 1 ;; esac ;;
		*)    case "$key_line" in *KEY_VOLUMEUP*) return 0 ;; *) return 1 ;; esac ;;
	esac
}

# default is the safe one: an update must never abort or silently replace the
# user's configs just because nobody was holding the phone
CONFIGURE=false
if [ ! -d "$PERSISTENT_DIR" ]; then
	# first install: there is nothing of the user's to keep, so the shipped
	# defaults are seeded without asking
	mkdir -p "$PERSISTENT_DIR"
	CONFIGURE=true
	ui_print "[*] First install: seeding default configs"
elif [ -d "$PERSISTENT_DIR" ]; then
	ui_print "[*] Existing configuration found in $PERSISTENT_DIR"
	ui_print "[*] VOLUME DOWN within 6s : replace configs with the shipped defaults"
	ui_print "[*] VOLUME UP / no press  : keep your configs (recommended)"
	if detect_key_press down; then
		ui_print "[*] Replace configs. Already backed up?"
		ui_print "[*] VOLUME UP within 6s : yes, replace - anything else: keep"
		if detect_key_press up; then
			CONFIGURE=true
		else
			ui_print "[!] Not confirmed - keeping your configs"
		fi
	fi
fi

CONFIG_DIR="$MODPATH/configs"

[ ! -d "$CONFIG_DIR" ] || [ -z "$(ls -A "$CONFIG_DIR" 2>/dev/null)" ] && ui_print "[!] No config files found" && exit 0

handle_files() {
	src_dir="$1"
	dst_dir="$2"
	files="$3"
	action="$4"
	DIFFERENT=""
	for file in $files; do
		src="$src_dir/$file"
		dst="$dst_dir/$file"
		if [ ! -f "$dst" ]; then
			mkdir -p "$dst_dir/$(dirname "$file")"
			cp "$src" "$dst"
			ui_print "[+] $file copied"
		elif ! cmp -s "$src" "$dst"; then
			DIFFERENT="$DIFFERENT $file"
		fi
	done
	if [ -n "$DIFFERENT" ]; then
		ui_print "[*] Changed files:"
		for file in $DIFFERENT; do
			ui_print "    - $file"
		done
		ui_print "[*] VOLUME UP to $action, DOWN to keep"
		if detect_key_press; then
			for file in $DIFFERENT; do
				mkdir -p "$dst_dir/$(dirname "$file")"
				cp "$src_dir/$file" "$dst_dir/$file"
				ui_print "[+] $file $action"
			done
		else
			ui_print "[+] Kept existing files"
		fi
	fi
}

if $CONFIGURE; then
	handle_files "$CONFIG_DIR" "$PERSISTENT_DIR" "scripts_bootcompleted.txt scripts_postfs.txt" "updated"
	CONFIG_FILES=$(get_all_files "$CONFIG_DIR" | grep -v '^scripts/')
	[ -n "$CONFIG_FILES" ] && handle_files "$CONFIG_DIR" "$PERSISTENT_DIR" "$CONFIG_FILES" "reset"
fi

rm -rf "$CONFIG_DIR"

# no kernel-side work here, ever: this module only drives ksu_susfs
if check_susfs_tool; then
	ui_print "[+] ksu_susfs found: $("$SUSFS_BIN" show version 2>/dev/null)"
else
	ui_print "[!] ksu_susfs not found at $SUSFS_BIN"
	ui_print "[!] this module does not download it: get the file yourself from your"
	ui_print "[!] kernel / SUSFS build and place it at $SUSFS_BIN (chmod 755)"
fi

if check_kernel_susfs; then
	ui_print "[+] Kernel reports CONFIG_KSU_SUSFS=y"
else
	ui_print "[!] Could not confirm CONFIG_KSU_SUSFS in /proc/config.gz"
fi

# pristine module.prop kept for crash recovery: the live status line rewrites
# module.prop, so a truncated one gets restored from this baseline
cp -f "$MODPATH/module.prop" "$MODPATH/module.prop.baseline" 2>/dev/null

chmod 755 "$MODPATH/nesusfsm.sh" "$MODPATH/bin/lua-aarch64" 2>/dev/null
chmod 644 "$MODPATH"/core/*.lua 2>/dev/null
chmod 644 "$MODPATH/post-fs-data.sh" "$MODPATH/service.sh" "$MODPATH/uninstall.sh" 2>/dev/null

# --- hot install ---------------------------------------------------------
# This module owns no /system files, no system.prop, no initrc and no preinit:
# everything it does is runtime work driven by ksu_susfs. An update can
# therefore take over immediately instead of ending in a reboot. First install
# keeps the reboot (nothing is running yet) and so does a MAJOR bump, the one
# release step allowed to change configs, paths or the boot contract.
OLD_MODULE_DIR=/data/adb/modules/nesusfsm
HOT_UPDATE=false
HOT_WHY=""
old_ver=""
new_ver=$(sed -n 's/^version=//p' "$MODPATH/module.prop" 2>/dev/null | head -n1)

if [ -f "$OLD_MODULE_DIR/module.prop" ] && [ -d "$PERSISTENT_DIR" ]; then
	old_ver=$(sed -n 's/^version=//p' "$OLD_MODULE_DIR/module.prop" 2>/dev/null | head -n1)
	old_major=${old_ver#v}
	old_major=${old_major%%.*}
	new_major=${new_ver#v}
	new_major=${new_major%%.*}

	if [ "$KSU_HAS_HOT_INSTALL" != "true" ]; then
		HOT_WHY="this KernelSU has no hot install support"
	elif [ -z "$old_major" ] || [ "$old_major" != "$new_major" ]; then
		HOT_WHY="major change ($old_ver -> $new_ver) may touch configs or paths"
	else
		HOT_UPDATE=true
	fi
fi

# anything that only a boot can apply disqualifies a hot install
for part in system system.prop initrc preinit post-mount.sh; do
	if [ -e "$MODPATH/$part" ]; then
		HOT_UPDATE=false
		HOT_WHY="the new version carries $part"
	fi
done

if $HOT_UPDATE; then
	chmod 755 "$MODPATH/hotinstall.sh"
	export MODULE_HOT_INSTALL_REQUEST=true
	export MODULE_HOT_RUN_SCRIPT=hotinstall.sh
	ui_print "[+] hot install: $old_ver -> $new_ver, no reboot needed"
	ui_print "[*] your configs in $PERSISTENT_DIR stay untouched"
elif [ -n "$old_ver" ]; then
	ui_print "[*] reboot to apply: $HOT_WHY"
fi
# --- end hot install ---

------------------------------------------------

if [ -d "$DEST_BIN_DIR" ]; then
	ui_print "[+] creating symlink in $DEST_BIN_DIR"
	ln -sf "/data/adb/modules/nesusfsm/nesusfsm.sh" "$DEST_BIN_DIR/nesusfsm"
fi

if [ ! -d "$PERSISTENT_DIR/.webui_config" ] || [ ! -f "$PERSISTENT_DIR/.webui_config/custom.css" ]; then
	mkdir -p "$PERSISTENT_DIR/.webui_config"
	mv "$MODPATH/custom.css" "$PERSISTENT_DIR/.webui_config/custom.css"
else
	rm -f "$MODPATH/custom.css"
fi

# EOF
