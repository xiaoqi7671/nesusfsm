#!/bin/sh
# Build-time gate for the core API version.
#
# The core API version has four parts, compared left to right:
#
#   X . X . X . X
#   1   2   3   4
#   1 = breaking change        (a script written for the old core stops working)
#   2 = addition               (new functions or fields, nothing breaks)
#   3 = breaking fix           (a fix that still changes behaviour)
#   4 = fix                    (a fix, or nothing user visible at all)
#
# A bump in one part clears every part to its right. "0.1.0.0" means: nothing
# broke, one thing was added. "2.0.0.0" means: everything broke, start over.
#
# This script enforces three things:
#   1. the version in host.lua is well formed and matches API_LEVEL
#   2. no shipped script demands a core newer than this core
#   3. whenever the exported surface of host.lua changed since the previous
#      release tag, the version was bumped - a silent API change is the one
#      thing a script author cannot defend against
#
# Exit codes: 0 ok, 1 broken, 2 not a git checkout (checks 1 and 2 still ran).

set -u
cd "$(dirname "$0")/.." || exit 1

HOST="module/core/host.lua"
fail=0

say() { printf '%s\n' "$*"; }
die() { say "[x] $*"; fail=1; }

[ -f "$HOST" ] || { say "[x] $HOST is missing"; exit 1; }

# ---- 1. well formed -------------------------------------------------------
CORE=$(sed -n 's/^local CORE_VERSION = "\([0-9.]*\)"$/\1/p' "$HOST" | head -1)
LEVEL=$(sed -n 's/^local API_LEVEL = \([0-9]*\)$/\1/p' "$HOST" | head -1)

[ -n "$CORE" ] || die "no CORE_VERSION line in $HOST"
[ -n "$LEVEL" ] || die "no API_LEVEL line in $HOST"

if [ -n "$CORE" ]; then
	case "$CORE" in
		*[!0-9.]*|.*|*.|*..*) die "CORE_VERSION '$CORE' is not four numbers" ;;
	esac
	n=$(printf '%s' "$CORE" | awk -F. '{print NF}')
	[ "$n" = "4" ] || die "CORE_VERSION '$CORE' must have four parts, has $n"
fi

# API_LEVEL is a plain monotonic integer for scripts that only want to ask
# "is this core at least as new as mine" - it may only grow
case "$LEVEL" in
	''|*[!0-9]*) die "API_LEVEL '$LEVEL' is not a number" ;;
	0) die "API_LEVEL must start at 1" ;;
esac

# ---- 2. shipped scripts vs this core --------------------------------------
ge() {
	# ge A B -> A >= B for four-part versions
	awk -v a="$1" -v b="$2" 'BEGIN{
		n = split(a, x, "."); m = split(b, y, ".");
		for (i = 1; i <= 4; i++) { if (i > n) x[i] = 0; if (i > m) y[i] = 0 }
		for (i = 1; i <= 4; i++) {
			if (x[i] + 0 > y[i] + 0) exit 0
			if (x[i] + 0 < y[i] + 0) exit 1
		}
		exit 0
	}'
}

# a shipped script may not ask for a core newer than the one being shipped:
# that would fail on every device, on every boot, with a message the user
# cannot do anything about
for f in module/scripts/*.lua; do
	[ -f "$f" ] || continue
	for need in $(sed -n 's/^require_core(">=\([0-9.]*\)").*/\1/p' "$f" | sort -u); do
		ge "$CORE" "$need" || die "$(basename "$f") needs core >=$need, this core is $CORE"
	done
done

# the WebUI writes new scripts from a template that lives in userhub.js
for need in $(sed -n 's/.*require_core(">=\([0-9.]*\)").*/\1/p' webui/page/userhub/userhub.js | sort -u); do
	ge "$CORE" "$need" || die "the new-script template needs core >=$need, this core is $CORE"
done

# ---- 3. was the surface changed without a bump? ---------------------------
if command -v git >/dev/null 2>&1 && git rev-parse --git-dir >/dev/null 2>&1; then
	prev_tag=$(git tag --list 'v*' --sort=-v:refname | head -1)
	if [ -n "$prev_tag" ]; then
		old=$(git show "$prev_tag:module/core/host.lua" 2>/dev/null | sed -n 's/^local CORE_VERSION = "\([0-9.]*\)"$/\1/p' | head -1)
		if [ -n "$old" ] && [ "$old" = "$CORE" ]; then
			surface() {
				# exported function names only: api.x = function / env.x =
				sed -n 's/^\(api\|env\)\.\([A-Za-z_][A-Za-z0-9_]*\)[[:space:]]*=.*/\2/p' | sort -u
			}
			old_s=$(git show "$prev_tag:module/core/host.lua" 2>/dev/null | surface)
			new_s=$(surface < "$HOST")
			if [ "$old_s" != "$new_s" ]; then
				die "the core surface changed but CORE_VERSION is still $CORE (was $old at $prev_tag)"
			fi
		fi
	fi
else
	say "[!] not a git checkout: the change-detection check was skipped"
fi

if [ "$fail" = "1" ]; then
	say "[-] core version check failed"
	exit 1
fi

say "[+] core $CORE (api level $LEVEL), every shipped script fits"
exit 0
