#!/system/bin/sh
#title=Hide maps
#author=NeSuSFSM
#desc=Hides zygisk libraries and module font files from memory maps

PATH=/data/adb/ksu/bin:/data/data/com.termux/files/usr/bin:$PATH

# temporaries live on tmpfs: a killed script must not leave files in the
# config dir, which belongs to you
TMP_DIR=/dev
[ -w "$TMP_DIR" ] || TMP_DIR=/data/local/tmp
LIST_FILE="$TMP_DIR/tmp_maps.txt"

: > "$LIST_FILE"

find /data/adb/modules -name "*.so" 2>/dev/null >> "$LIST_FILE"

find /data/adb/modules -type f \( -name "*.ttf" -o -name "*.otf" -o -name "*.ttc" \) 2>/dev/null >> "$LIST_FILE"

sort -u "$LIST_FILE" -o "$LIST_FILE"

if [ -s "$LIST_FILE" ]; then
	if nesusfsm --apply-sus-maps "$LIST_FILE"; then
		echo "[+] map hiding applied successfully"
		echo "[*] reboot recommended for changes to take full effect"
	else
		echo "[-] map hiding apply failed"
		echo "[*] no reboot required"
	fi
else
	echo "[*] no paths found to hide"
	echo "[*] nothing applied"
fi

rm -f "$LIST_FILE"