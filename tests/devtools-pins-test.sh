#!/bin/sh
# platform: host-agnostic
# spec: xcode/pins.tsv, clt/pins.tsv -- every row is well-formed: its field count, a sha256, numeric sizes,
#       an https URL, a minimum OS, and a short name that is the kind glued to the version with each dot a
#       hyphen (6.2 gives xcode6-2), as shipyard names SDKs
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
fail=0

check_pins() {
  _kind="$1" _fields="$2" _f="$root/$1/pins.tsv"
  [ -f "$_f" ] || { echo "FAIL: no $_f" >&2; fail=1; return; }
  _rows=0
  while IFS= read -r _line; do
    case "$_line" in ''|'#'*) continue ;; esac
    _rows=$((_rows + 1))
    _bad="$(printf '%s\n' "$_line" | awk -F '\t' -v n="$_fields" -v kind="$_kind" '
      {
        if (NF != n) { print "has " NF " fields, not " n; exit }
        ver = $1; short = $2
        want = kind; v = ver; gsub(/\./, "-", v); want = want v
        if (short != want) { print "short name " short " is not " want; exit }
        url = (n == 8) ? $4 : $3; sha = (n == 8) ? $5 : $4
        if (url !~ /^https:\/\/[^ ]+$/) { print "url " url " is not https"; exit }
        if (sha !~ /^[0-9a-f]{64}$/) { print "sha256 " sha " is malformed"; exit }
        for (i = n - 2; i <= n - 1; i++) if ($i !~ /^[0-9]+$/) { print "size field " i " is not a number"; exit }
        if ($n !~ /^10\.[0-9]+(\.[0-9]+)?$/) { print "minimum OS " $n " is malformed"; exit }
        if (n == 8 && $3 !~ /^(CLTools_Executables|DevSDK)_OSX[0-9]+$/) { print "pkg " $3 " is unknown"; exit }
      }')"
    [ -z "$_bad" ] || { echo "FAIL: $_kind/pins.tsv: $_line: $_bad" >&2; fail=1; }
  done < "$_f"
  if [ "$_rows" -gt 0 ]; then echo "ok: $_kind/pins.tsv ($_rows rows)"; else echo "FAIL: $_kind/pins.tsv has no rows" >&2; fail=1; fi
}

check_pins xcode 7
check_pins clt 8

# spec: clt/pins.tsv -- a version's CLTools_Executables row comes before its DevSDK row: the product uses
#       the first row, and --system installs them in file order
if awk -F '\t' '!/^#/ && NF { if ($3 ~ /^DevSDK/) dev[$1] = 1; else if ($1 in dev) bad = 1 } END { exit bad }' "$root/clt/pins.tsv" 2>/dev/null; then
  echo "ok: clt executables before devsdk"
else
  echo "FAIL: clt/pins.tsv lists a DevSDK row before its CLTools_Executables row" >&2; fail=1
fi

exit "$fail"
