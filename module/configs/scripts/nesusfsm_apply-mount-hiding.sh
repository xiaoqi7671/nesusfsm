#!/system/bin/sh
#title=Hide mounts
#author=NeSuSFSM
#desc=Hides module mounts redirected to system paths

PATH=/data/adb/ksu/bin:/data/data/com.termux/files/usr/bin:$PATH

# temporaries live on tmpfs: a killed script must not leave files in the
# config dir, which belongs to you
TMP_DIR=/dev
[ -w "$TMP_DIR" ] || TMP_DIR=/data/local/tmp
LIST_FILE="$TMP_DIR/tmp_mounts.txt"

: > "$LIST_FILE"

while IFS=' ' read -r device mount_point fs_type remainder; do
	case "$mount_point" in
		/data/adb/modules/*)
			echo "$mount_point" >> "$LIST_FILE"
			;;
	esac
done < /proc/mounts

while IFS=' ' read -r device mount_point fs_type remainder; do
	case "$device" in
		/data/adb/modules/*)
			echo "$mount_point" >> "$LIST_FILE"
			;;
	esac
done < /proc/mounts

sort -u "$LIST_FILE" -o "$LIST_FILE"

if [ -s "$LIST_FILE" ]; then
	if nesusfsm --apply-sus-paths-loop "$LIST_FILE"; then
		echo "[+] mount hiding applied successfully"
		echo "[*] reboot recommended if you want the resulting state to be refreshed from boot"
	else
		echo "[-] mount hiding apply failed"
		echo "[*] no reboot required"
	fi
else
	echo "[*] no suspicious mounts found, nothing applied"
	echo "[*] no reboot required"
fi

rm -f "$LIST_FILE"