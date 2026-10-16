#!/usr/bin/env bash
# Structural checks for a generated .bls save (AGENTS.md section 4).
# Usage: scripts/savecheck.sh <file.bls>
# Exit 0 when every check passes, 1 otherwise. Never dumps the file.
set -u
F="${1:?usage: scripts/savecheck.sh <file.bls>}"
[ -f "$F" ] || { echo "FAIL: no such file: $F"; exit 1; }

fail=0
say() { if [ "$2" = 0 ]; then echo "ok: $1"; else echo "FAIL: $1"; fail=1; fi; }

HDR='This is a Blockland save file.  You probably shouldn'"'"'t modify it cause you'"'"'ll screw it up.'
[ "$(sed -n '1p' "$F" | tr -d '\r')" = "$HDR" ]; say "line 1 exact header" "$?"

N="$(sed -n '2p' "$F" | tr -d '\r')"
case "$N" in ''|*[!0-9]*) say "line 2 is a description count" 1; exit 1;;
*) say "line 2 is a description count ($N)" 0;; esac

# 64 colour lines follow the N description lines; each holds 4 numbers.
LO=$((3 + N)); HI=$((3 + N + 63))
NCOL="$(sed -n "${LO},${HI}p" "$F" | awk 'NF==4{c++} END{print c+0}')"
[ "$NCOL" = 64 ]; say "exactly 64 colour lines of 4 fields (saw $NCOL)" "$?"

# Then exactly one `Linecount B` line, then B brick lines (+-OWNER extras aside).
LL=$((HI + 1))
LC_LINE="$(sed -n "${LL}p" "$F" | tr -d '\r')"
case "$LC_LINE" in
	"Linecount "*) B="${LC_LINE#Linecount }"; say "Linecount present ($B)" 0;;
	*) say "Linecount present" 1; exit 1;;
esac

# Brick line per AGENTS.md section 4: everything before the first `"` is
# the uiName (may end in a space — real saves do that), then exactly one
# space, then 12 fields where print may be empty (an empty print shows
# as a double space, so token-counting splits miscount — match shape).
BAD_FIELDS="$(awk -v start="$((LL + 1))" 'NR>=start && !/^\+-/ { if ($0 !~ /^[^"]*" ([^ ]+ ){6}[^ ]* ([^ ]+ ){4}[^ ]+\r?$/) bad++ } END{print bad+0}' "$F")"
[ "$BAD_FIELDS" = 0 ]; say "every brick line matches the 12-field shape ($BAD_FIELDS bad)" "$?"

COUNTED="$(awk -v start="$((LL + 1))" 'NR>=start && !/^\+-/{c++} END{print c+0}' "$F")"
[ "$COUNTED" = "$B" ]; say "brick count matches Linecount ($COUNTED==$B)" "$?"

if file "$F" | grep -q "CRLF"; then say "CRLF line endings" 0; else say "CRLF line endings" 1; fi

exit "$fail"
