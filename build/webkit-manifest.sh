#!/bin/sh
# platform: host-agnostic -- a maintainer's script, not shipped; it opens Apple's packages as longboat webkit fetch does
#   usage: build/webkit-manifest.sh <short> [<cache>]
#          fetches <short>'s pinned files into <cache> (default: $TMPDIR/longboat-webkit-cache, kept between runs),
#          assembles the set by its recipe without checking it, and writes webkit/<short>/manifest from the tree,
#          keeping the leading # comment block of the one there. Exit 1 naming each binary a no-macho layer dropped
#          that no later layer supplies and the recipe has no drop for.
#          The shipyard scripts are the pinned ones (components/shipyard/version), unless LONGBOAT_SHIPYARD_DIR names
#          others; a set not yet registered there is registered for this run only.
# spec: .superpowers/specs/2026-11-29-longboat-webkit-design.md "Files in the repo" -- a set's manifest is generated
#       once from a reviewed assembly and committed; the tooling is a maintainer script
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
[ $# -ge 1 ] && [ $# -le 2 ] && [ -n "$1" ] || { echo "usage: build/webkit-manifest.sh <short> [<cache>]" >&2; exit 2; }
short=$1
cache=${2:-${TMPDIR:-/tmp}/longboat-webkit-cache}
LIBEXEC=$root/src
. "$LIBEXEC/progress.sh"
. "$LIBEXEC/devtools.sh"
. "$LIBEXEC/webkit.sh"

S=$(mktemp -d "${TMPDIR:-/tmp}/longboat-wkmanifest.XXXXXX")
_lb_ww=""
trap 'lb_wk_cleanup; rm -rf "$S"' EXIT
trap 'exit 1' HUP INT TERM

if [ -z "${LONGBOAT_SHIPYARD_DIR:-}" ]; then
  sh "$root/build/shipyard-scripts.sh" extract "$(cat "$root/components/shipyard/version")" "$S/shipyard"
  LONGBOAT_SHIPYARD_DIR=$S/shipyard
fi
export LONGBOAT_SHIPYARD_DIR

ver=$(awk -F '\t' -v s="$short" '!/^#/ && $2 == s { print $1; exit }' "$(lb_dt_pins webkit)")
[ -n "$ver" ] || { echo "webkit-manifest: $(lb_dt_pins webkit) pins no $short" >&2; exit 1; }
rc=0
sh "$LONGBOAT_SHIPYARD_DIR/product-name.sh" identifier "$short" >/dev/null 2>&1 || rc=$?
case "$rc" in
  0) ;;
  1) reg=${MAVERGREEN_PRODUCT_NAMES:-$LONGBOAT_SHIPYARD_DIR/product-names}
     { cat "$reg"; echo "$short dev.mavergreen.longboat.$short longboat"; } > "$S/product-names"
     MAVERGREEN_PRODUCT_NAMES=$S/product-names
     export MAVERGREEN_PRODUCT_NAMES
     echo "webkit-manifest: $short is not registered in shipyard yet; registered for this run only" >&2 ;;
  *) echo "webkit-manifest: the shipyard scripts in $LONGBOAT_SHIPYARD_DIR cannot say whether $short is registered" >&2
     exit 1 ;;
esac

out=$(lb_wk_dir "$short")/manifest
mkdir -p "$(dirname "$out")"
lb_progress_init 5
lb_step_show 2 "fetching $(lb_dt_files webkit "$ver" | wc -l | tr -d ' ') files" lb_dt_fetch webkit "$ver" "$cache" >/dev/null
_lb_ww=$(lb_dt_workdir webkit)
lb_wk_layers "$ver" "$cache" "$_lb_ww" "$short"
lb_wk_unsupplied "$_lb_ww/tree" "$_lb_ww/recipe"
{
  if [ -f "$out" ]; then awk '!/^#/ { exit } { print }' "$out"; fi
  lb_wk_manifest "$_lb_ww/tree"
} > "$S/manifest"
cat "$S/manifest" > "$out"
echo "webkit-manifest: wrote $out ($(grep -vc '^#' "$out") entries)" >&2
