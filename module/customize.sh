#!/bin/sh

DEST_BIN_DIR=/data/adb/ksu/bin
PERSISTENT_DIR=/data/adb/nesusfsm

. "$MODPATH/utils.sh"

banner "$MODPATH"

ui_print "[%] customize.sh "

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
if [ -d "$PERSISTENT_DIR" ]; then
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
	if [ -d "$CONFIG_DIR/scripts" ]; then
		handle_files "$CONFIG_DIR/scripts" "$PERSISTENT_DIR/scripts" "$(get_all_files "$CONFIG_DIR/scripts")" "updated"
	fi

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

chmod 755 "$MODPATH/nesusfsm.sh"
chmod 644 "$MODPATH/post-fs-data.sh" "$MODPATH/service.sh" "$MODPATH/uninstall.sh" 2>/dev/null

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
