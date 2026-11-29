#!/bin/sh
# platform: host-agnostic
# spec: webkit/pins.tsv, webkit/<short>/recipe, webkit/<short>/manifest -- every pin row has its 8 fields, an
#       https URL, a sha256, numeric sizes (expanded_bytes the same on every row of a set), an OS, and a short
#       name that is webkit glued to the version with each dot a hyphen; exactly one set per OS; every file a
#       recipe's layer names is pinned for its set; every manifest is sorted by path and parses. An empty pin
#       file passes, so the checks stand before the first set is pinned.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
fail=0
pins="$root/webkit/pins.tsv"

[ -f "$pins" ] || { echo "FAIL: no $pins" >&2; exit 1; }

check_rows() {
  _bad="$(awk -F '\t' '
    /^#/ || !NF { next }
    {
      if (NF != 8) { print $0 ": has " NF " fields, not 8"; next }
      v = $1; gsub(/\./, "-", v)
      if ($2 != "webkit" v) { print $0 ": short name " $2 " is not webkit" v; next }
      if ($3 !~ /^[^ \/]+$/) { print $0 ": file " $3 " is malformed"; next }
      if ($4 !~ /^https:\/\/[^ ]+$/) { print $0 ": url " $4 " is not https"; next }
      if ($5 !~ /^[0-9a-f]{64}$/) { print $0 ": sha256 " $5 " is malformed"; next }
      if ($6 !~ /^[0-9]+$/ || $7 !~ /^[0-9]+$/) { print $0 ": a size is not a number"; next }
      if ($8 !~ /^10\.[0-9]+$/) { print $0 ": OS " $8 " is malformed"; next }
      if (($1 in xb) && xb[$1] != $7) { print $0 ": expanded_bytes differs within the set"; next }
      if (($1 in os) && os[$1] != $8) { print $0 ": OS differs within the set"; next }
      xb[$1] = $7; os[$1] = $8
      if (($1 SUBSEP $3) in seen) { print $0 ": file listed twice"; next }
      seen[$1, $3] = 1
    }
    END {
      for (v in os) { if ((os[v] in byos) && byos[os[v]] != v) print "OS " os[v] " has two sets"; byos[os[v]] = v }
    }' "$pins")"
  [ -z "$_bad" ] || { printf 'FAIL: webkit/pins.tsv: %s\n' "$_bad" >&2; fail=1; return; }
  echo "ok: webkit/pins.tsv ($(awk '!/^#/ && NF' "$pins" | wc -l | tr -d ' ') rows)"
}

check_recipes() {
  for _d in "$root"/webkit/*/; do
    [ -d "$_d" ] || continue
    _short="$(basename "$_d")"
    [ -f "$_d/recipe" ] || { echo "FAIL: webkit/$_short has no recipe" >&2; fail=1; continue; }
    _missing="$(awk -F '\t' -v s="$_short" 'FNR == NR { if (!/^#/ && $2 == s) pinned[$3] = 1; next }
      { split($0, w, " "); if (w[1] == "layer" && !(w[2] in pinned)) print w[2] }' "$pins" "$_d/recipe" | sort -u)"
    if [ -n "$_missing" ]; then
      echo "FAIL: webkit/$_short/recipe layers not pinned for $_short: $_missing" >&2; fail=1
    else
      echo "ok: webkit/$_short/recipe layers are pinned"
    fi
  done
}

check_manifests() {
  for _m in "$root"/webkit/*/manifest; do
    [ -f "$_m" ] || continue
    _bad="$(LC_ALL=C awk -F '\t' '
      /^#/ || !NF { next }
      {
        t = $1
        if (t == "d") { if (NF != 2) { print NR ": d line has " NF " fields"; exit } }
        else if (t == "f") {
          if (NF != 4 || $2 !~ /^[x-]$/ || $3 !~ /^[0-9a-f]{64}$/) { print NR ": malformed f line"; exit }
        }
        else if (t == "l") { if (NF != 3 || $2 == "") { print NR ": malformed l line"; exit } }
        else { print NR ": unknown type " t; exit }
        if (NR > 1 && last != "" && !((last "") < ($NF ""))) { print NR ": " $NF " is not after " last; exit }
        last = $NF
      }' "$_m")"
    if [ -n "$_bad" ]; then echo "FAIL: $_m: $_bad" >&2; fail=1; else echo "ok: $_m is sorted and parses"; fi
  done
}

check_rows
check_recipes
check_manifests
exit "$fail"
