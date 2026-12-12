#!/system/bin/sh
#title=Spoof uname
#author=NeSuSFSM
#desc=Spoofs kernel version and build info from uname

PATH=/data/adb/ksu/bin:/data/data/com.termux/files/usr/bin:$PATH

# temporaries live on tmpfs: a killed script must not leave files in the
# config dir, which belongs to you
TMP_DIR=/dev
[ -w "$TMP_DIR" ] || TMP_DIR=/data/local/tmp
CONF_FILE="$TMP_DIR/tmp_uname.txt"

base_ver=$(cat /proc/version | awk '{print $3}' | grep -oE '^[0-9]+\.[0-9]+\.[0-9]+')
build_info="#1 SMP PREEMPT $(getprop ro.build.date | tr -s ' ')"

if ksud boot-info current-kmi >/dev/null 2>&1; then
	kmi_tag=$(ksud boot-info current-kmi | cut -d'-' -f1)
	final_release="${base_ver}-${kmi_tag}-11-g$(cat /proc/sys/kernel/random/boot_id | tr -d '-' | cut -c1-12)"
else
	final_release="${base_ver}-g$(cat /proc/sys/kernel/random/boot_id | tr -d '-' | cut -c1-8)"
fi

cat > "$CONF_FILE" << EOF
release=${final_release}
version=${build_info}
EOF

if nesusfsm --apply-uname "$CONF_FILE"; then
	echo "[+] uname spoofed successfully"
	echo "[*] reboot recommended for processes started after boot to consistently observe the spoofed values"
else
	echo "[-] uname spoof apply failed"
	echo "[*] reboot not required"
fi

rm -f "$CONF_FILE"