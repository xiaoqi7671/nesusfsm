#!/bin/sh
# The backup page reads one JSON document that awk builds from a 7z listing.
# The 7z binary is an Android ELF and cannot run here, so this feeds the parser a
# captured listing: what is checked is the parsing, not the archiver.
set -u
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

mkdir -p "$T/bin" "$T/backups" "$T/data/.state" "$T/mod"
cat > "$T/bin/7zr" <<'STUB'
#!/bin/sh
cmd="$1"; shift
case "$cmd" in
	i) echo "7-Zip (r) 26.06 : Copyright (c) 1999-2026 Igor Pavlov" ; exit 0 ;;
	l)
		# The real tool reads exactly one archive; anything after it is an entry
		# name filter. Accepting a list here is what hid the bug: the page called
		# it with every snapshot at once and only ever saw the first one.
		arch=""
		for a in "$@"; do
			case "$a" in -*) continue ;; esac
			arch="$a"; break
		done
		cat "$arch.listing" 2>/dev/null
		exit 0
		;;
	e)
		# -so MANIFEST is the fallback when the reason marker is not there
		arch=""; want=""
		for a in "$@"; do
			case "$a" in -*) continue ;; esac
			if [ -z "$arch" ]; then arch="$a"; else want="$a"; fi
		done
		[ "$want" = "MANIFEST" ] && sed -n '/^reason=/{s/^reason=//;p;q;}' "$arch.listing" 2>/dev/null
		exit 0
		;;
esac
exit 0
STUB
chmod +x "$T/bin/7zr"

# two snapshots, one with a chinese reason, one with quotes and a slash
mk() {
	# the page takes the size from the file itself, so the fake must have one
	truncate -s "$2" "$T/backups/$1.7z"
	cat > "$T/backups/$1.7z.listing" <<LIST
7-Zip (r) 26.06 : Copyright (c) 1999-2026 Igor Pavlov

Listing archive: $T/backups/$1.7z

--
Path = $T/backups/$1.7z
Type = 7z
Physical Size = $2
Headers Size = 200
Method = LZMA2:12 7z
Solid = -
Blocks = 3

----------
Path = MANIFEST
Size = 120
Packed Size = 130

Path = META_reason=$3
Size = 0
Packed Size = 0

Path = config.txt
Size = 400
Packed Size = 210
LIST
}
mk snap-20261212-193053 14336 '升级前自动快照'
mk snap-20261212-200000 20480 'webui:manual'

SEVEN_Z="$T/bin/7zr"
MODDIR="$T/mod"
PERSISTENT_DIR="$T/data"
. "$(dirname "$0")/../module/utils.sh"
BACKUP_ROOT="$T/backups"
STATE_DIR="$T/data/.state"
MODULE_PROP_KEEP="$T/backups/module.prop.keep"

out=$(backup_page_json)
printf '%s' "$out" > "$T/out.json"

python3 - "$T/out.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
st, snaps = d['status'], d['snapshots']
assert st['count'] == 2, st
assert st['legacy'] == 0, st
assert snaps[0]['reason'] == '升级前自动快照', snaps[0]
assert snaps[0]['time'] == '2026-12-12 19:30:53', snaps[0]
assert snaps[1]['reason'] == 'webui:manual', snaps[1]
assert st['latest'] == 'snap-20261212-200000', st
assert snaps[0]['size'] == '14K', snaps[0]
assert st['used'] == '34K', st
print('  ok   json parses, reasons, times and sizes come out right')
PY
[ $? -eq 0 ] || { echo "[x] backup json"; exit 1; }
echo "[+] backup json: pass"
