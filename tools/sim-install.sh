#!/bin/sh
# Install the built zip into a fake root so the installer and the CLI can be
# exercised on a Linux box, without a phone and without /data/adb.
#
#   tools/sim-install.sh [ROOT] [ZIP]
#
# default ROOT=/tmp/nesusfsm-sim, ZIP=build/nesusfsm_v<version>.zip
#
# what it does: rewrites the absolute /data/adb paths inside the extracted files
# to live under ROOT, adds the two device bits the module expects (getprop and
# ksu_susfs), runs customize.sh, then leaves the module at
# ROOT/modules/nesusfsm with tools/stub-7zr.sh installed as bin/7zr so the shell
# side of the snapshots can be exercised. bin/lua-aarch64 is aarch64: the Lua
# half only runs if you pass a qemu wrapper via QEMU_AARCH64=..., otherwise the
# install still completes and the shell commands still work.
set -eu

here=$(cd "$(dirname "$0")/.." && pwd)
ROOT=${1:-/tmp/nesusfsm-sim}
ZIP=${2:-$(ls -1 "$here"/build/nesusfsm_v*.zip 2>/dev/null | tail -1)}
[ -n "$ZIP" ] && [ -f "$ZIP" ] || { echo "[-] no zip to install"; exit 1; }

echo "[*] root : $ROOT"
echo "[*] zip  : $ZIP"
rm -rf "$ROOT"
mkdir -p "$ROOT/update" "$ROOT/modules" "$ROOT/modules_update" \
         "$ROOT/backups" "$ROOT/data" "$ROOT/ksu/bin" "$ROOT/bin" "$ROOT/tmp"

unzip -q "$ZIP" -d "$ROOT/update/nesusfsm"

# longest paths first, or /data/adb/nesusfsm would eat the prefix of the others
find "$ROOT/update/nesusfsm" -type f \( -name '*.sh' -o -name '*.prop' -o -name '*.md5' \
	-o -name '*.lua' -o -name '*.txt' -o -name '*.json' \) -print0 2>/dev/null |
	xargs -0 -r sed -i \
		-e "s|/data/adb/modules_update/nesusfsm|$ROOT/modules_update/nesusfsm|g" \
		-e "s|/data/adb/modules/nesusfsm|$ROOT/modules/nesusfsm|g" \
		-e "s|/data/adb/nesusfsm_backups|$ROOT/backups|g" \
		-e "s|/data/adb/nesusfsm|$ROOT/data|g" \
		-e "s|/data/adb/ksu/bin|$ROOT/ksu/bin|g" \
		-e "s|/data/local/tmp|$ROOT/tmp|g" \
		-e "s|_arch=arm64|_arch=aarch64|g" 2>/dev/null || true

# device bits
printf '#!/bin/sh\necho arm64\n' > "$ROOT/bin/getprop"
printf '#!/bin/sh\nexit 0\n' > "$ROOT/ksu/bin/ksu_susfs"
chmod 755 "$ROOT/bin/getprop" "$ROOT/ksu/bin/ksu_susfs"

# aarch64 Lua: only if the caller supplied a wrapper
if [ -n "${QEMU_AARCH64:-}" ]; then
	sed -i "s|^LUA_BIN=.*|LUA_BIN=\"$QEMU_AARCH64\"|" \
		"$ROOT/update/nesusfsm/nesusfsm.sh" 2>/dev/null || true
	echo "[*] lua  : wrapped with $QEMU_AARCH64"
else
	echo "[!] lua  : no QEMU_AARCH64 - Lua scripts will not run here"
fi

echo "[*] install:"
( cd "$ROOT/update/nesusfsm" && sh -c '
	ui_print() { echo "    $*"; }
	MODPATH=$1; export MODPATH
	. "$MODPATH/customize.sh"' _ "$ROOT/update/nesusfsm" ) || {
	echo "[-] installer failed"; exit 1; }

[ -d "$ROOT/update/nesusfsm" ] && cp -a "$ROOT/update/nesusfsm" "$ROOT/modules/" 2>/dev/null || true
[ -d "$ROOT/modules_update/nesusfsm" ] && cp -a "$ROOT/modules_update/nesusfsm" "$ROOT/modules/nesusfsm" 2>/dev/null || true

M="$ROOT/modules/nesusfsm"
[ -d "$M" ] || { echo "[-] module dir missing after install"; exit 1; }

cp "$here/tools/stub-7zr.sh" "$M/bin/7zr"
chmod 755 "$M/bin/7zr"

echo "[*] module: $M"
echo "    cd $M && sh ./nesusfsm.sh --status"
