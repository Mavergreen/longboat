#!/bin/sh
# platform: host-agnostic
# spec: src/webkit.sh lb_webkit_fetch, lb_wk_assemble -- longboat webkit fetch downloads a set's files against their
#       pins, checks Apple's signature on each pkg until the certificate's expiry, unpacks and overlays the recipe's
#       layers in a work dir its trap removes, checks the tree against the set's manifest, and hands it over as
#       DIR/<short> with a MANIFEST. The fixture set is two pkgs built here and served from file://; its pins,
#       recipe and manifest are written here. Stub pkgutil, date, df, id and uname stand in, so nothing needs root.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
LB="$root/src/longboat"
: "${SHIPYARD_SCRIPTS:=/usr/local/mavergreen/shipyard/share/cmake/MavericksShipyard/scripts}"
LONGBOAT_SHIPYARD_DIR="${LONGBOAT_SHIPYARD_DIR:-$SHIPYARD_SCRIPTS}"
export LONGBOAT_SHIPYARD_DIR

T=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/longboat-wkfetch.XXXXXX")" && pwd)
trap 'rm -rf "$T"' EXIT
fail=0
umask 022
# spec: the cache, work and output paths may hold spaces; pin URLs may not (tests/devtools-pins-test.sh)
mkdir -p "$T/tmp space"
TMPDIR="$T/tmp space"
export TMPDIR

is_darwin() { [ "$(uname -s)" = Darwin ]; }
real_date="$(command -v date)"
FW=System/Library/Frameworks
WC="Library/Widgets/Web Clip.wdgt"
SHORT=webkit9537-78-2
tab="$(printf '\t')"

# spec: src/webkit.sh -- an Info.plist as Apple's bundles carry them, CFBundleVersion and all
plist() {
  cat <<EOS
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0">
<dict>
	<key>CFBundleIdentifier</key>
	<string>$1</string>
	<key>CFBundleVersion</key>
	<string>$2</string>
</dict>
</plist>
EOS
}
# spec: src/webkit.sh _lb_wk_macho -- a tiny fat Mach-O: its magic, then bytes that tell one from another
macho() { printf '\312\376\272\276%s' "$1"; }
mkcpio() { bsdtar -cf - --format odc -C "$1" .; }
mkxar() {
  if is_darwin; then
    # platform: guarded macOS-only call -- is_darwin
    (cd "$2" && xar --compression none -cf "$1" Payload)
  else
    (cd "$2" && bsdtar --format xar --options xar:compression=none -cf "$1" Payload)
  fi
}

# spec: .superpowers/specs/2026-11-29-longboat-webkit-design.md "Assembly steps" -- 10.9's shape in small: the first
#       layer has the complete bundle (symlinks, resources, an older binary it must not supply) and the Web Clip; the
#       second supplies the binary and a newer Info.plist
mkdir -p "$T/l1/$FW/Fake.framework/Versions/A/Resources" "$T/l1/$WC" "$T/l1/$FW/Untaken.framework" \
  "$T/l2/$FW/Fake.framework/Versions/A/Resources" "$T/served" "$T/flat1" "$T/flat2"
macho old > "$T/l1/$FW/Fake.framework/Versions/A/Fake"
chmod 755 "$T/l1/$FW/Fake.framework/Versions/A/Fake"
plist com.apple.Fake 9537.0.1 > "$T/l1/$FW/Fake.framework/Versions/A/Resources/Info.plist"
echo resource > "$T/l1/$FW/Fake.framework/Versions/A/Resources/strings.txt"
ln -s A "$T/l1/$FW/Fake.framework/Versions/Current"
ln -s Versions/Current/Resources "$T/l1/$FW/Fake.framework/Resources"
ln -s Versions/Current/Fake "$T/l1/$FW/Fake.framework/Fake"
plist com.apple.widget.webclip 9537.78.1 > "$T/l1/$WC/Info.plist"
echo js > "$T/l1/$WC/clip.js"
echo untaken > "$T/l1/$FW/Untaken.framework/u"
macho new > "$T/l2/$FW/Fake.framework/Versions/A/Fake"
chmod 755 "$T/l2/$FW/Fake.framework/Versions/A/Fake"
plist com.apple.Fake 9537.78.2 > "$T/l2/$FW/Fake.framework/Versions/A/Resources/Info.plist"
mkcpio "$T/l1" | gzip -c > "$T/flat1/Payload"
mkxar "$T/served/Base.pkg" "$T/flat1"
mkcpio "$T/l2" | bzip2 -c > "$T/flat2/Payload"
mkxar "$T/served/Update.pkg" "$T/flat2"

# spec: src/webkit.sh lb_wk_assemble -- the tree the two layers make: the first's, its Mach-O dropped, untaken left
#       out, the second's written over it
mkdir -p "$T/want"
(cd "$T/l1" && tar -cf - System/Library/Frameworks/Fake.framework Library) | (cd "$T/want" && tar -xpf -) \
  || { echo "FAIL: cannot make the wanted tree" >&2; exit 1; }
cp -p "$T/l2/$FW/Fake.framework/Versions/A/Fake" "$T/want/$FW/Fake.framework/Versions/A/Fake"
cp -p "$T/l2/$FW/Fake.framework/Versions/A/Resources/Info.plist" "$T/want/$FW/Fake.framework/Versions/A/Resources/Info.plist"

# platform: macOS has shasum; a Linux without perl has only coreutils' sha256sum
sha() { if command -v shasum >/dev/null 2>&1; then shasum -a 256 < "$1"; else sha256sum < "$1"; fi | cut -c1-64; }
pinrow() {
  printf '9537.78.2\t%s\t%s\tfile://%s\t%s\t%s\t1000000\t10.9\n' "$SHORT" "$1" "$T/served/$1" "${2:-$(sha "$T/served/$1")}" \
    "$(wc -c < "$T/served/$1" | tr -d ' ')"
}
mkdir -p "$T/pins" "$T/badpins" "$T/wk/$SHORT" "$T/badwk/$SHORT"
{ echo "# fixture"; pinrow Base.pkg; pinrow Update.pkg; } > "$T/pins/webkit.tsv"
{ pinrow Base.pkg; pinrow Update.pkg 0000000000000000000000000000000000000000000000000000000000000000; } > "$T/badpins/webkit.tsv"
cat > "$T/wk/$SHORT/recipe" <<EOS
# the fixture set: a complete bundle without binaries, then the binaries
layer Base.pkg Payload no-macho
take $FW/Fake.framework
take${tab}$WC
layer Update.pkg Payload
take $FW/Fake.framework
note the fixture's own note
EOS
cp "$T/wk/$SHORT/recipe" "$T/badwk/$SHORT/recipe"

LONGBOAT_PINS_DIR="$T/pins"
LONGBOAT_WEBKIT_DIR="$T/wk"
MAVERGREEN_PRODUCT_NAMES="$T/registry"
LONGBOAT_ROOT="$T/root"
SHIPYARD_FETCH_BACKOFF=0
SHIPYARD_FETCH_TRIES=1
export LONGBOAT_PINS_DIR LONGBOAT_WEBKIT_DIR MAVERGREEN_PRODUCT_NAMES LONGBOAT_ROOT SHIPYARD_FETCH_BACKOFF SHIPYARD_FETCH_TRIES
echo "$SHORT dev.mavergreen.longboat.$SHORT longboat" > "$T/registry"

# spec: src/webkit.sh lb_wk_manifest -- the set's manifest is the wanted tree's, under a comment block
{
  echo "# the fixture's manifest"
  ( LIBEXEC="$root/src"; . "$root/src/devtools.sh"; . "$root/src/webkit.sh"; lb_wk_manifest "$T/want" ) || exit 1
} > "$T/wk/$SHORT/manifest" || { echo "FAIL: cannot make the fixture manifest" >&2; exit 1; }
awk -F '\t' -v OFS='\t' '$NF == "Library/Widgets/Web Clip.wdgt/clip.js" { $3 = "1111111111111111111111111111111111111111111111111111111111111111" } { print }' \
  "$T/wk/$SHORT/manifest" > "$T/badwk/$SHORT/manifest"

# spec: stubs. pkgutil says "signed Apple Software" (bin/stubs) or fails, logging each call (bin/sigfail); date says
#       today, +%Y-%m-%d, is 2028-01-01 (bin/before) or 2029-04-14 (bin/after), and is the real one otherwise; df
#       says the disk is nearly full (bin/lowdisk); uname says Darwin (bin/darwin); id says 501 (bin/user)
mkdir -p "$T/bin/stubs" "$T/bin/sigfail" "$T/bin/before" "$T/bin/after" "$T/bin/lowdisk" "$T/bin/darwin" "$T/bin/user"
printf '#!/bin/sh\nprintf "Package \\"%%s\\":\\n   Status: signed Apple Software\\n" "$2"\n' > "$T/bin/stubs/pkgutil"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s/pkgutil.log"\nprintf "Package \\"%%s\\":\\n   Status: no signature\\n" "$2"\nexit 1\n' "$T" > "$T/bin/sigfail/pkgutil"
for d in before:2028-01-01 after:2029-04-14; do
  printf '#!/bin/sh\ncase "$*" in *+%%Y-%%m-%%d*) echo %s ;; *) exec "%s" "$@" ;; esac\n' "${d#*:}" "$real_date" > "$T/bin/${d%%:*}/date"
done
printf '#!/bin/sh\necho "Filesystem 1024-blocks Used Available Capacity Mounted on"\necho "/dev/disk0s2 100000000 99999000 1000 99%% /"\n' > "$T/bin/lowdisk/df"
printf '#!/bin/sh\necho Darwin\n' > "$T/bin/darwin/uname"
printf '#!/bin/sh\necho 501\n' > "$T/bin/user/id"
chmod 755 "$T"/bin/*/*

check() {
  if "$@"; then echo "ok: $1"; else echo "FAIL: $1" >&2; fail=1; fi
}

# spec: src/webkit.sh lb_webkit_fetch -- wf <PATH prefix> <args...>: longboat webkit with the stubs after the prefix, its exit status in $rc
wf() { _p="$1"; shift; rc=0; rm -f "$T/pkgutil.log"
  PATH="$_p${_p:+:}$T/bin/stubs:$PATH" sh "$LB" webkit "$@" >"$T/out" 2>"$T/err" || rc=$?; }
said() { echo "exit $rc, out '$(cat "$T/out")', err '$(cat "$T/err")'" >&2; }
no_work_dir() {
  [ -z "$(ls -A "$TMPDIR" | grep '^longboat-webkit\.' || true)" ] || { echo "a work dir is left: $(ls -A "$TMPDIR")" >&2; return 1; }
}
# spec: src/webkit.sh lb_wk_manifest -- the handed-over tree, MANIFEST aside
tree_manifest() {
  ( LIBEXEC="$root/src"; . "$root/src/devtools.sh"; . "$root/src/webkit.sh"; lb_wk_manifest "$1" ) | grep -v "${tab}MANIFEST\$"
}

test_fetch_assembles_into_dir() {
  wf "" fetch 9537.78.2 --into "$T/d1 space"
  [ "$rc" -eq 0 ] && [ "$(cat "$T/out")" = "$T/d1 space/$SHORT" ] || { said; return 1; }
  m="$T/d1 space/$SHORT/MANIFEST"
  grep -q "Base.pkg.*$(sha "$T/served/Base.pkg")" "$m" && grep -q "Update.pkg.*$(sha "$T/served/Update.pkg")" "$m" \
    && grep -q "$FW/Fake.framework.*9537.78.2" "$m" && grep -q "Web Clip.wdgt.*9537.78.1" "$m" \
    && grep -q "the fixture's own note" "$m" || { echo "MANIFEST: $(cat "$m")" >&2; return 1; }
  tree_manifest "$T/d1 space/$SHORT" > "$T/got"
  grep -v '^#' "$T/wk/$SHORT/manifest" | diff - "$T/got" >&2 || { echo "the tree differs from the manifest" >&2; return 1; }
  for s in "[1/6] checking free space" "[2/6] fetching 2 files" "[3/6] checking Apple's signatures" \
    "[4/6] unpacking layer 1 of 2" "[4/6] unpacking layer 2 of 2" "[5/6] checking every file against the manifest" \
    "[6/6] writing MANIFEST"; do
    grep -qF "$s" "$T/err" || { echo "no step '$s' in: $(cat "$T/err")" >&2; return 1; }
  done
  no_work_dir
}

test_fetch_by_os() {
  wf "" fetch 10.9 --into "$T/d2"
  [ "$rc" -eq 0 ] && [ "$(cat "$T/out")" = "$T/d2/$SHORT" ] || { said; return 1; }
  tree_manifest "$T/d2/$SHORT" > "$T/got"
  grep -v '^#' "$T/wk/$SHORT/manifest" | diff - "$T/got" >&2
}

test_fetch_bad_sha_refuses() {
  rc=0
  PATH="$T/bin/stubs:$PATH" LONGBOAT_PINS_DIR="$T/badpins" sh "$LB" webkit fetch 10.9 --into "$T/d3" >"$T/out" 2>"$T/err" || rc=$?
  [ "$rc" -eq 1 ] && [ ! -e "$T/d3/$SHORT" ] && [ ! -s "$T/out" ] || { said; return 1; }
  [ ! -e "$T/d3/cache/Update.pkg" ] || { echo "the bad download stayed in the cache" >&2; return 1; }
  no_work_dir
}

test_fetch_manifest_mismatch_cleans_up() {
  rc=0
  PATH="$T/bin/stubs:$PATH" LONGBOAT_WEBKIT_DIR="$T/badwk" sh "$LB" webkit fetch 10.9 --into "$T/d4" >"$T/out" 2>"$T/err" || rc=$?
  [ "$rc" -eq 1 ] && grep -q "Web Clip.wdgt/clip.js" "$T/err" && [ ! -e "$T/d4/$SHORT" ] && [ ! -s "$T/out" ] || { said; return 1; }
  [ -z "$(ls -A "$T/d4" | grep -v '^cache$' || true)" ] || { echo "left in $T/d4: $(ls -A "$T/d4")" >&2; return 1; }
  no_work_dir
}

test_signature_before_expiry() {
  wf "$T/bin/darwin:$T/bin/before:$T/bin/sigfail" fetch 10.9 --into "$T/d5"
  [ "$rc" -eq 1 ] && grep -q "Apple's signature" "$T/err" && [ ! -e "$T/d5/$SHORT" ] || { said; return 1; }
  grep -q -- '--check-signature' "$T/pkgutil.log" || { echo "pkgutil was not asked" >&2; return 1; }
  no_work_dir
}

test_signature_after_expiry() {
  wf "$T/bin/after:$T/bin/sigfail" fetch 10.9 --into "$T/d6"
  [ "$rc" -eq 0 ] && [ "$(cat "$T/out")" = "$T/d6/$SHORT" ] || { said; return 1; }
  [ "$(grep -c 'skipped' "$T/err")" -eq 1 ] && grep 'skipped' "$T/err" | grep -q '2029-04-14' \
    || { echo "want one note naming the expiry: $(cat "$T/err")" >&2; return 1; }
  [ ! -s "$T/pkgutil.log" ] || { echo "pkgutil was asked after the expiry: $(cat "$T/pkgutil.log")" >&2; return 1; }
}

test_space_checked_before_download() {
  wf "$T/bin/lowdisk" fetch 10.9 --into "$T/d7"
  [ "$rc" -eq 1 ] && grep -q 'GB free' "$T/err" && [ -z "$(ls -A "$T/d7/cache" 2>/dev/null)" ] || { said; return 1; }
  [ ! -e "$T/d7/$SHORT" ] && no_work_dir
}

test_cached_files_are_reused() {
  wf "" fetch 10.9 --into "$T/d8"
  [ "$rc" -eq 0 ] || { said; return 1; }
  rm -rf "$T/d8/$SHORT"
  mv "$T/served" "$T/served.gone"
  wf "" fetch 10.9 --into "$T/d8"
  mv "$T/served.gone" "$T/served"
  [ "$rc" -eq 0 ] && [ "$(cat "$T/out")" = "$T/d8/$SHORT" ] && [ -f "$T/d8/$SHORT/MANIFEST" ] || { said; return 1; }
}

test_fetch_defaults_to_the_current_dir() {
  mkdir -p "$T/d9"
  rc=0
  (cd "$T/d9" && PATH="$T/bin/stubs:$PATH" sh "$LB" webkit fetch 10.9) >"$T/out" 2>"$T/err" || rc=$?
  [ "$rc" -eq 0 ] && [ "$(cat "$T/out")" = "$T/d9/$SHORT" ] && [ -f "$T/d9/$SHORT/MANIFEST" ] && [ -f "$T/d9/cache/Base.pkg" ] \
    || { said; return 1; }
}

test_fetch_refuses_an_existing_set() {
  mkdir -p "$T/d10/$SHORT"
  echo mine > "$T/d10/$SHORT/keep"
  wf "" fetch 10.9 --into "$T/d10"
  [ "$rc" -eq 1 ] && grep -q "remove it" "$T/err" && grep -qF "$T/d10/$SHORT" "$T/err" \
    && [ "$(cat "$T/d10/$SHORT/keep")" = mine ] && [ ! -e "$T/d10/cache" ] || { said; return 1; }
}

test_fetch_usage() {
  wf "" fetch
  [ "$rc" -eq 2 ] && grep -q 'usage: longboat webkit' "$T/err" || { said; return 1; }
  wf "" fetch 10.9 --into
  [ "$rc" -eq 2 ] && grep -q 'usage: longboat webkit' "$T/err" || { said; return 1; }
  wf "" fetch 10.9 10.6
  [ "$rc" -eq 2 ] && grep -q 'usage: longboat webkit' "$T/err" || { said; return 1; }
  wf "" fetch 10.8 --into "$T/d11"
  [ "$rc" -eq 2 ] && grep -q "offered: 9537.78.2 (10.9)" "$T/err" && [ ! -e "$T/d11" ] || { said; return 1; }
}

# spec: tests/webkit-layer-test.sh linuxbin -- a PATH of the system's own tools, as links, without bsdtar or 7-Zip,
#       and a uname stub saying Linux
linuxbin() {
  mkdir -p "$1"
  for _d in /bin /usr/bin; do
    for _p in "$_d"/*; do
      _b="${_p##*/}"
      case "$_b" in bsdtar|7z|7zz|7za|7zr|uname) continue ;; esac
      [ -e "$1/$_b" ] || ln -s "$_p" "$1/$_b"
    done
  done
  printf '#!/bin/sh\necho Linux\n' > "$1/uname"
  chmod 755 "$1/uname"
}

test_linux_without_bsdtar_refuses_before_download() {
  linuxbin "$T/nobsd"
  rc=0
  PATH="$T/nobsd" /bin/sh "$LB" webkit fetch 10.9 --into "$T/d12" >"$T/out" 2>"$T/err" || rc=$?
  [ "$rc" -eq 1 ] && grep -q bsdtar "$T/err" && [ -z "$(ls -A "$T/d12/cache" 2>/dev/null)" ] || { said; return 1; }
}

# spec: src/webkit.sh lb_webkit_fetch -- an interrupted fetch leaves no work dir, no part dir and no DIR/<short>. bin/block's
#       xar and bsdtar, whichever opens the first layer on this host, note their pid and wait to be killed.
test_interrupt_cleans_up() {
  mkdir -p "$T/bin/block"
  for _x in xar bsdtar; do
    printf '#!/bin/sh\necho $$ > "%s/blocked"\nexec sleep 60\n' "$T" > "$T/bin/block/$_x"
  done
  chmod 755 "$T/bin/block"/*
  rm -f "$T/blocked"
  wf "" fetch 10.9 --into "$T/d13"
  [ "$rc" -eq 0 ] || { said; return 1; }
  rm -rf "$T/d13/$SHORT"
  PATH="$T/bin/block:$T/bin/stubs:$PATH" sh "$LB" webkit fetch 10.9 --into "$T/d13" >"$T/out" 2>"$T/err" &
  _pid=$!
  _n=0
  while [ ! -s "$T/blocked" ] && [ "$_n" -lt 300 ]; do sleep 0.1 2>/dev/null || sleep 1; _n=$((_n + 1)); done
  [ -s "$T/blocked" ] || { kill "$_pid" 2>/dev/null; echo "the fetch never reached a layer: $(cat "$T/err")" >&2; return 1; }
  grep -q 'unpacking layer 1 of 2' "$T/err" || { kill "$_pid"; echo "blocked outside a layer step: $(cat "$T/err")" >&2; return 1; }
  kill -s TERM "$_pid"
  rc=0
  wait "$_pid" || rc=$?
  [ "$rc" -ne 0 ] || { said; return 1; }
  ! kill -0 "$(cat "$T/blocked")" 2>/dev/null || { echo "the layer's worker outlived the fetch" >&2; return 1; }
  [ ! -e "$T/d13/$SHORT" ] && [ -z "$(ls -A "$T/d13" | grep -v '^cache$' || true)" ] \
    || { echo "left in $T/d13: $(ls -A "$T/d13")" >&2; return 1; }
  no_work_dir
}

test_uninstall_resolves_the_os() {
  wf "$T/bin/darwin:$T/bin/user" uninstall 10.9
  [ "$rc" -eq 2 ] && grep -q 'needs root: sudo longboat webkit uninstall 9537.78.2' "$T/err" || { said; return 1; }
  wf "$T/bin/darwin:$T/bin/user" uninstall 10.8
  [ "$rc" -eq 2 ] && grep -q "offered: 9537.78.2 (10.9)" "$T/err" || { said; return 1; }
}

for t in test_fetch_assembles_into_dir test_fetch_by_os test_fetch_bad_sha_refuses test_fetch_manifest_mismatch_cleans_up \
  test_signature_before_expiry test_signature_after_expiry test_space_checked_before_download test_cached_files_are_reused \
  test_fetch_defaults_to_the_current_dir test_fetch_refuses_an_existing_set test_fetch_usage test_linux_without_bsdtar_refuses_before_download \
  test_interrupt_cleans_up test_uninstall_resolves_the_os; do
  check "$t"
done
exit "$fail"
