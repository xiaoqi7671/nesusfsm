#!/bin/sh
# NeSuSFSM - config merge
#
# A config file has two kinds of content: the words, which belong to the
# package, and the values, which belong to the user. On upgrade the words are
# replaced and the values carried over.
#
# The dangerous case is a *list* file (sus_paths.txt, sus_maps.txt,
# kstat_paths.txt, open_redirect.txt, cmdline_or_bootconfig.txt): its content is
# not KEY=value, and a merge written for KEY=value throws every line away. That
# is not a cosmetic bug - it is the user's data. So a file is only ever
# rewritten when every line of it is a comment or a KEY=value pair; anything
# else is left exactly as it is.

# is_kv_file <file> -> 0 when the file is comments and KEY=value lines only
is_kv_file() {
	[ -f "$1" ] || return 1
	# a bare word, a path, a slash, a space inside a value: all fine as long as
	# the line starts with KEY=. a line that does not is data we must not touch
	while IFS= read -r _line || [ -n "$_line" ]; do
		case "$_line" in
			''|'#'*) continue ;;
			*=*) : ;;
			*) return 1 ;;
		esac
	done < "$1"
	return 0
}

# merge_kv <template> <live> -> prints the merged file on stdout
merge_kv() {
	awk '
		FNR == NR {
			if (match($0, /^[A-Za-z_][A-Za-z0-9_]*=/)) {
				k = substr($0, 1, RLENGTH - 1)
				if (!(k in seen)) { seen[k] = 1; val[k] = substr($0, RLENGTH + 1) }
			}
			next
		}
		{
			if (match($0, /^[A-Za-z_][A-Za-z0-9_]*=/)) {
				k = substr($0, 1, RLENGTH - 1)
				if (k in val) { print k "=" val[k]; used[k] = 1; next }
			}
			print
		}
		END {
			for (k in val) if (!(k in used)) print k "=" val[k]
		}
	' "$2" "$1"
}
