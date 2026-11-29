#!/bin/sh
# platform: host-agnostic -- a maintainer's script, not shipped; its list mode also runs inside CI's clean 10.9 guest
#   usage: build/webkit-reference.sh list <short> <root>
#          prints, in the manifest's line format, every entry of <root> (a clean OS's /, mounted or extracted) at the
#          set's paths: each path the recipe takes that no other take holds, all under it, and its parent dirs
#          build/webkit-reference.sh <short> <reference-listing-or-root>
#          compares webkit/<short>/manifest, its # comment block aside, with such a listing (a file, as list wrote it)
#          or with the listing it makes of <root> (a dir): prints each differing line by path, - for the manifest's
#          and + for the reference's, and exits 1 when any differs, 0 when none does
# spec: .superpowers/specs/2026-11-29-longboat-webkit-design.md "The manifest's independent check" -- before a set's
#       manifest is committed it is compared with a clean install of its OS, and every difference is explained in
#       the manifest's comment block; the comparison tooling is a maintainer script
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
LIBEXEC=$root/src
. "$LIBEXEC/devtools.sh"
. "$LIBEXEC/webkit.sh"

usage() {
  echo "usage: build/webkit-reference.sh list <short> <root> | <short> <reference-listing-or-root>" >&2
  exit 2
}

S=$(mktemp -d "${TMPDIR:-/tmp}/longboat-wkreference.XXXXXX")
trap 'rm -rf "$S"' EXIT
trap 'exit 1' HUP INT TERM

# spec: build/webkit-reference.sh -- the set's paths: the recipe's takes, less any another take holds
roots() {
  lb_wk_recipe "$1" > "$S/recipe"
  awk -F '\t' '$1 == "take" { print $2 }' "$S/recipe" | LC_ALL=C sort -u > "$S/takes"
  awk 'NR == FNR { t[++n] = $0; next }
    { for (i = 1; i <= n; i++) if (t[i] != $0 && index($0, t[i] "/") == 1) next; print }' "$S/takes" "$S/takes"
}

list() {
  [ -d "$2" ] || { echo "webkit-reference: $2 is not a dir" >&2; exit 1; }
  roots "$1" > "$S/roots"
  _tree=$2
  set --
  while IFS= read -r _r; do set -- "$@" "$_r"; done < "$S/roots"
  lb_wk_manifest "$_tree" "$@"
}

[ $# -ge 2 ] || usage
if [ "$1" = list ]; then
  [ $# -eq 3 ] || usage
  list "$2" "$3"
  exit 0
fi
[ $# -eq 2 ] || usage
short=$1 ref=$2
manifest=$(lb_wk_dir "$short")/manifest
[ -f "$manifest" ] || { echo "webkit-reference: no manifest at $manifest" >&2; exit 1; }
if [ -d "$ref" ]; then
  list "$short" "$ref" > "$S/reference"
elif [ -f "$ref" ]; then
  awk '!/^#/ && NF' "$ref" > "$S/reference"
else
  echo "webkit-reference: $ref is neither a listing nor a dir" >&2
  exit 1
fi
awk '!/^#/ && NF' "$manifest" | LC_ALL=C sort > "$S/m.sorted"
LC_ALL=C sort "$S/reference" > "$S/r.sorted"
{ LC_ALL=C comm -23 "$S/m.sorted" "$S/r.sorted" | awk -F '\t' '{ print $NF "\t0\t-" $0 }'
  LC_ALL=C comm -13 "$S/m.sorted" "$S/r.sorted" | awk -F '\t' '{ print $NF "\t1\t+" $0 }'
} | LC_ALL=C sort -t "$(printf '\t')" -k1,1 -k2,2 | cut -f3- > "$S/diff"
cat "$S/diff"
[ ! -s "$S/diff" ]
