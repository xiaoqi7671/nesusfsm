#!/bin/sh
# A stand-in for module/bin/7zr for testing on a machine that cannot execute the
# real one (it is an aarch64 Android binary linked against bionic). It covers
# exactly the surface the module uses, and it reproduces the one behaviour that
# caused a real bug: `7z l` takes ONE archive, everything after it filters entry
# names. Do not "improve" that part - the bug it catches is the reason this file
# exists.
#
#   a  -t7z -ms=off -mx=5 OUT.7z @LIST     create (tar underneath)
#   l  -slt ARCHIVE                       list, 7z -slt style
#   x  -y -oDIR ARCHIVE                   extract
#   e  -so ARCHIVE MANIFEST               print one member
#   i                                     version banner
set -u
cmd="${1:-}"; shift || true

case "$cmd" in
i)
	echo "7-Zip (r) 26.06 : Copyright (c) 1999-2026 Igor Pavlov : Public domain"
	exit 0
	;;
a)
	arch=""; list=""; members=""
	for a in "$@"; do
		case "$a" in
		-t*|-m*) continue ;;
		@*) list="${a#@}" ;;
		*) if [ -z "$arch" ]; then arch="$a"; else members="$members $a"; fi ;;
		esac
	done
	[ -n "$arch" ] || exit 1
	if [ -z "$list" ]; then
		[ -n "$members" ] || exit 1
		list=$(mktemp)
		for f in $members; do printf '%s\n' "$f" >> "$list"; done
	fi
	[ -s "$list" ] || { rm -f "$list"; exit 1; }
	tar -cf "$arch" -T "$list" || exit 1
	{
		echo "--"
		echo "Path = $arch"
		echo "Type = 7z"
		echo "Physical Size = $(wc -c < "$arch" | tr -d ' ')"
		echo "----------"
		while IFS= read -r f; do
			echo "Path = $f"
			echo "Size = $(wc -c < "$f" 2>/dev/null || echo 0)"
			echo
		done < "$list"
	} > "$arch.listing"
	[ "$list" != "$*" ] && case "$list" in /tmp/*) rm -f "$list" ;; esac
	exit 0
	;;
l)
	arch=""
	for a in "$@"; do case "$a" in -*) continue ;; esac; arch="$a"; break; done
	[ -n "$arch" ] || exit 1
	cat "$arch.listing" 2>/dev/null
	exit 0
	;;
x)
	dst=""; arch=""
	for a in "$@"; do
		case "$a" in
		-o*) dst="${a#-o}" ;;
		-*) continue ;;
		*) [ -z "$arch" ] && arch="$a" ;;
		esac
	done
	[ -n "$arch" ] || exit 1
	mkdir -p "$dst" || exit 1
	tar -xf "$arch" -C "$dst"
	exit 0
	;;
e)
	arch=""; want=""
	for a in "$@"; do
		case "$a" in -so) continue ;; -*) continue ;; esac
		if [ -z "$arch" ]; then arch="$a"; else want="$a"; fi
	done
	[ -n "$arch" ] || exit 1
	t=$(mktemp -d)
	tar -xf "$arch" -C "$t" 2>/dev/null
	[ -n "$want" ] && cat "$t/$want" 2>/dev/null
	rm -rf "$t"
	exit 0
	;;
esac
exit 1
