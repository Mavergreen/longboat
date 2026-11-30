#!/bin/sh
# platform: host-agnostic
#   usage: stage-webkit.sh LIBEXEC   copies webkit/pins.tsv to LIBEXEC/pins/webkit.tsv and each webkit/<short>/'s
#          recipe and manifest to LIBEXEC/webkit/<short>/, from the repo this script is in
# spec: src/webkit.sh lb_wk_dir -- a set's recipe and manifest sit at $LIBEXEC/webkit/<short>/ and its pins beside
#       the other kinds'; no Apple file is shipped, the user's Mac assembles the set. build/package.sh and
#       tests/linux-tarball-test.sh both call this, so the stage and its test cannot drift
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
[ $# -eq 1 ] && [ -n "$1" ] || { echo "usage: stage-webkit.sh LIBEXEC" >&2; exit 2; }
LIBEXEC="$1"
mkdir -p "$LIBEXEC/pins"
cp "$ROOT/webkit/pins.tsv" "$LIBEXEC/pins/webkit.tsv"
for d in "$ROOT"/webkit/*/; do
  s="$(basename "$d")"
  mkdir -p "$LIBEXEC/webkit/$s"
  cp "$d/recipe" "$d/manifest" "$LIBEXEC/webkit/$s/"
done
