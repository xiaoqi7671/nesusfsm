#!/bin/sh
# NeSuSFSM - NewSuSFSManager
# Static check: does any shell script write into the config directory?
#
# The config dir (/data/adb/nesusfsm) holds the user's settings. Only three
# files are allowed to touch it:
#   module/nesusfsm.sh   the CLI: the merge, the uname rewrite, the list files
#   module/utils.sh      backup, self-heal, state
#   module/customize.sh  the installer, and only when you ask for a reset
#   module/uninstall.sh  removal on uninstall
# Everything else - the boot hooks and the bundled scripts - must pass a list
# file to the CLI and write its own temporaries somewhere that is not the
# config dir (tmpfs), so a killed script cannot leave junk in user data.
#
# Exit 1 on any violation, so local-build.sh can gate on it.

set -u

ROOT=$(cd "$(dirname "$0")/.." && pwd)
CFG="/data/adb/nesusfsm"

# files allowed to write there
is_owner() {
	case "$1" in
		module/nesusfsm.sh|module/utils.sh|module/customize.sh|module/uninstall.sh) return 0 ;;
		*) return 1 ;;
	esac
}

scan() {
	file="$1"
	awk -v cfg="$CFG" -v f="$file" '
	FNR == NR {
		# pass 1: which variables point into the config dir
		if (match($0, /^[ \t]*[A-Za-z_][A-Za-z0-9_]*=/)) {
			name = substr($0, RSTART, RLENGTH)
			sub(/^[ \t]*/, "", name); sub(/=.*/, "", name)
			val = $0; sub(/^[^=]*=/, "", val); gsub(/["\047]/, "", val)
			if (index(val, cfg) == 1) vars[name] = 1
		}
		next
	}
	{
		line = $0
		sub(/^[ \t]+/, "", line)
		if (line ~ /^#/ || line == "") next

		# does this line touch the config dir at all?
		hit = index(line, cfg) > 0
		if (!hit) {
			for (v in vars) {
				if (index(line, "$" v) > 0 || index(line, "${" v "}") > 0) { hit = 1; break }
			}
		}
		if (!hit) next

		# remove the harmless redirects before looking for writes
		l = line
		gsub(/[0-9]?>&[0-9]/, "", l)
		gsub(/[0-9]?>[ \t]*\/dev\/null/, "", l)

		w = 0
		if (l ~ />>/) w = 1
		else if (l ~ /(^|[^0-9&>])>/) w = 1
		if (l ~ /sed[ \t]+-i/) w = 1
		if (l ~ /(^|[|;&( \t])(cp|mv|rm|tee|truncate|touch|install|dd)[ \t]/) w = 1
		if (l ~ /(exec|eval)[ \t]+[0-9]*>/) w = 1

		if (w) printf "%s:%d: %s\n", f, FNR, line
	}
	' "$file" "$file"
}

cd "$ROOT" || exit 1

found=0
for f in module/*.sh module/configs/scripts/*.sh; do
	[ -f "$f" ] || continue
	is_owner "$f" && continue
	out=$(scan "$f")
	if [ -n "$out" ]; then
		echo "$out"
		found=$((found + 1))
	fi
done

if [ "$found" -gt 0 ]; then
	echo ""
	echo "[x] $found file(s) write into $CFG"
	echo "    pass a .txt list to the CLI instead, and keep temporaries on tmpfs"
	exit 1
fi

echo "[+] no script outside $CFG's owners writes into the config dir"
exit 0
