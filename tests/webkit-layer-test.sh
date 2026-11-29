#!/bin/sh
# platform: host-agnostic
# spec: src/webkit.sh -- lb_wk_recipe normalizes a set's recipe, and lb_wk_layer opens a layer's containers by their
#       magic bytes (a flat pkg, a gzip, bzip2 or plain cpio Payload, a DMG, a tarball) and extracts only the taken
#       paths, keeping symlinks and modes; lb_wk_cleanup, from a trap, detaches every mount and removes the work dir.
#       Fixtures are built here, every one with a Web Clip.wdgt path holding a space and a framework's symlinks.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
: "${SHIPYARD_SCRIPTS:=/usr/local/mavergreen/shipyard/share/cmake/MavericksShipyard/scripts}"
LONGBOAT_SHIPYARD_DIR="${LONGBOAT_SHIPYARD_DIR:-$SHIPYARD_SCRIPTS}"
export LONGBOAT_SHIPYARD_DIR

T=$(mktemp -d "${TMPDIR:-/tmp}/longboat-wklayer.XXXXXX")
Tp=$(cd "$T" && pwd -P)
is_darwin() { [ "$(uname -s)" = Darwin ]; }
# spec: src/webkit.sh lb_wk_cleanup -- the mount points under <prefix> of the images attached now, from hdiutil info's
#       device lines
attached() {
  # platform: guarded macOS-only call -- every caller checks is_darwin first
  hdiutil info 2>/dev/null | awk -F '\t' -v p="$1" '/^\/dev\// && index($NF, p) == 1 { print $NF }'
}
# spec: src/webkit.sh lb_wk_cleanup -- a failed test must not leave a fixture image attached
teardown() {
  if is_darwin; then
    # platform: guarded macOS-only call -- is_darwin
    attached "$Tp/" | sort -r | while IFS= read -r _m; do hdiutil detach -quiet -force "$_m" 2>/dev/null || true; done
  fi
  rm -rf "$T"
}
trap teardown EXIT
fail=0
umask 022
mkdir -p "$T/tmp"
TMPDIR="$T/tmp"
export TMPDIR

check() {
  if "$@"; then echo "ok: $1"; else echo "FAIL: $1" >&2; fail=1; fi
}

# spec: src/webkit.sh -- the openers are functions fetch calls; a subshell sources the libraries, makes the work dir
#       and cleans up as fetch's trap will
wk() {
  rc=0
  ( LIBEXEC="$root/src"; . "$root/src/devtools.sh"; . "$root/src/webkit.sh"
    _lb_ww="$(lb_dt_workdir webkit)"; trap 'lb_wk_cleanup' EXIT; "$@" ) >"$T/out" 2>"$T/err" || rc=$?
}

FW=System/Library/Frameworks
WC="Library/Widgets/Web Clip.wdgt"
TAKES="$FW/Fake.framework|$WC"

# spec: src/webkit.sh lb_wk_layer -- the tree every fixture holds: the two taken paths, an untaken
#       sibling framework, and Xake.framework, which the cpio and tar fixtures rename to fake.framework, so a layer
#       holds two names differing only in case
mktree() {
  mkdir -p "$1/$FW/Fake.framework/Versions/A/Resources" "$1/$WC" "$1/$FW/Untaken.framework" "$1/$FW/Xake.framework"
  echo js > "$1/$WC/x.js"
  echo plist > "$1/$FW/Fake.framework/Versions/A/Resources/Info.plist"
  printf 'binary' > "$1/$FW/Fake.framework/Versions/A/Fake"
  chmod 755 "$1/$FW/Fake.framework/Versions/A/Fake"
  ln -s A "$1/$FW/Fake.framework/Versions/Current"
  ln -s Versions/Current/Resources "$1/$FW/Fake.framework/Resources"
  echo untaken > "$1/$FW/Untaken.framework/u"
  echo clash > "$1/$FW/Xake.framework/clash"
}
mkcpio() { bsdtar -cf - --format odc -s ',Xake,fake,' -C "$1" .; }
mkxar() {
  _out="$1" _dir="$2"
  shift 2
  if is_darwin; then
    # platform: guarded macOS-only call -- is_darwin
    (cd "$_dir" && xar --compression none -cf "$_out" "$@")
  else
    (cd "$_dir" && bsdtar --format xar --options xar:compression=none -cf "$_out" "$@")
  fi
}

mkdir -p "$T/fx/tree"
mktree "$T/fx/tree"
mkdir -p "$T/fx/flat" "$T/fx/nested/inner.pkg" "$T/fx/raw" "$T/fx/sdk/MacOSX10.6.sdk" "$T/fx/inball"
mkcpio "$T/fx/tree" | gzip -c > "$T/fx/flat/Payload"
mkxar "$T/fx/gzip.pkg" "$T/fx/flat" Payload
mkcpio "$T/fx/tree" | bzip2 -c > "$T/fx/nested/inner.pkg/Payload"
mkxar "$T/fx/outer.pkg" "$T/fx/nested" inner.pkg
mkcpio "$T/fx/tree" > "$T/fx/raw/Payload"
mkxar "$T/fx/raw.pkg" "$T/fx/raw" Payload
mktree "$T/fx/sdk/MacOSX10.6.sdk"
bsdtar -cJf "$T/fx/sdk.tar.xz" -s ',Xake,fake,' -C "$T/fx/sdk" MacOSX10.6.sdk
cp "$T/fx/gzip.pkg" "$T/fx/inball/x.pkg"
bsdtar -czf "$T/fx/inball.tar.gz" -C "$T/fx/inball" x.pkg

# spec: src/webkit.sh lb_wk_layer -- x.pkg>Meta.dmg>Base.dmg, the Recovery HD Update's shape
mkdmg() {
  [ -f "$T/fx/dmg.pkg" ] && return 0
  mkdir -p "$T/fx/base" "$T/fx/meta" "$T/fx/dmgpkg"
  mktree "$T/fx/base"
  # platform: guarded macOS-only call -- every caller checks is_darwin first
  hdiutil create -quiet -srcfolder "$T/fx/base" -volname 'Fixture Base' -format UDZO "$T/fx/meta/Base.dmg"
  # platform: guarded macOS-only call -- every caller checks is_darwin first
  hdiutil create -quiet -srcfolder "$T/fx/meta" -volname 'Fixture Meta' -format UDZO "$T/fx/dmgpkg/Meta.dmg"
  mkxar "$T/fx/dmg.pkg" "$T/fx/dmgpkg" Meta.dmg
}

layer() {
  _lf="$1" _lc="$2" _lr="$3" _lo="$4"
  _old_ifs="$IFS"; IFS='|'
  set -- $TAKES
  IFS="$_old_ifs"
  wk lb_wk_layer "$_lf" "$_lc" "$_lr" "$_lo" "$@"
}

# spec: src/webkit.sh lb_wk_layer -- only the taken paths, with the framework's symlinks and the binary's exec bit
expect_tree() {
  [ "$rc" -eq 0 ] || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
  _got="$(cd "$1" && find . | LC_ALL=C sort)"
  _want="$(LC_ALL=C sort <<EOS
.
./Library
./Library/Widgets
./$WC
./$WC/x.js
./System
./System/Library
./$FW
./$FW/Fake.framework
./$FW/Fake.framework/Resources
./$FW/Fake.framework/Versions
./$FW/Fake.framework/Versions/A
./$FW/Fake.framework/Versions/A/Fake
./$FW/Fake.framework/Versions/A/Resources
./$FW/Fake.framework/Versions/A/Resources/Info.plist
./$FW/Fake.framework/Versions/Current
EOS
)"
  [ "$_got" = "$_want" ] || { echo "tree in $1:" >&2; echo "$_got" >&2; return 1; }
  _f="$1/$FW/Fake.framework"
  [ -h "$_f/Versions/Current" ] && [ "$(readlink "$_f/Versions/Current")" = A ] \
    && [ -h "$_f/Resources" ] && [ "$(readlink "$_f/Resources")" = Versions/Current/Resources ] \
    || { echo "symlinks lost in $1" >&2; return 1; }
  [ -x "$_f/Versions/A/Fake" ] && [ ! -x "$_f/Versions/A/Resources/Info.plist" ] \
    || { echo "modes lost in $1" >&2; return 1; }
  [ "$(cat "$1/$WC/x.js")" = js ] || { echo "Web Clip content lost in $1" >&2; return 1; }
}

test_flat_pkg_gzip_payload() {
  layer "$T/fx/gzip.pkg" Payload "" "$T/o-flat"
  expect_tree "$T/o-flat"
}

test_nested_component_bzip2_payload() {
  layer "$T/fx/outer.pkg" inner.pkg/Payload "" "$T/o-nested"
  expect_tree "$T/o-nested"
}

test_dmg_in_pkg() {
  is_darwin || { echo "skip: test_dmg_in_pkg needs hdiutil to build its fixture" >&2; return 0; }
  mkdmg
  layer "$T/fx/dmg.pkg" "Meta.dmg>Base.dmg" "" "$T/o-dmg"
  expect_tree "$T/o-dmg" || return 1
  [ -z "$(attached "$Tp/")" ] || { echo "an image is still attached: $(attached "$Tp/")" >&2; return 1; }
}

test_tar_root() {
  layer "$T/fx/sdk.tar.xz" "" MacOSX10.6.sdk "$T/o-tar"
  expect_tree "$T/o-tar"
}

# spec: src/webkit.sh _lb_wk_unpack -- an AppleDouble ._ entry in a tarball (the 10.6 SDK's mirror has one beside every
#       header) is its sibling's metadata, never a file of the set: a Mac's tar folds it into the sibling, and bsdtar
#       elsewhere skips it, so both hosts make the same tree
test_tarball_appledouble_is_metadata() {
  _h="$T/fx/ad/MacOSX10.6.sdk/$FW/Fake.framework/Versions/A/Headers"
  mkdir -p "$_h"
  echo '/* header */' > "$_h/Fake.h"
  # spec: src/webkit.sh _lb_wk_unpack -- a 120-byte AppleDouble header with no attributes, as the 10.6 SDK's mirror has
  printf '\000\005\026\007\000\002\000\000Mac OS X        \000\002\000\000\000\011\000\000\000\062\000\000\000\106\000\000\000\002\000\000\000\170' \
    > "$_h/AD_Fake.h"
  dd if=/dev/zero bs=1 count=38 2>/dev/null >> "$_h/AD_Fake.h"
  printf 'ATTR\000\000\000\000\000\000\000\170\000\000\000\170' >> "$_h/AD_Fake.h"
  dd if=/dev/zero bs=1 count=24 2>/dev/null >> "$_h/AD_Fake.h"
  # platform: a Mac's bsdtar folds a ._ name into its sibling even as it writes the archive; its pax writes the name
  if is_darwin; then
    (cd "$T/fx/ad" && pax -w -x ustar -s ',AD_,._,' MacOSX10.6.sdk) | bzip2 -c > "$T/fx/ad.tar.bz2"
  else
    bsdtar -cjf "$T/fx/ad.tar.bz2" -s ',AD_,._,' -C "$T/fx/ad" MacOSX10.6.sdk
  fi
  bsdtar -tf "$T/fx/ad.tar.bz2" | grep -q '/\._Fake\.h$' || { echo "the fixture tarball has no ._ entry" >&2; return 1; }
  wk lb_wk_layer "$T/fx/ad.tar.bz2" "" MacOSX10.6.sdk "$T/o-ad" "$FW/Fake.framework/Versions/A/Headers"
  [ "$rc" -eq 0 ] || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
  _got="$(cd "$T/o-ad/$FW/Fake.framework/Versions/A/Headers" && ls -A)"
  [ "$_got" = Fake.h ] || { echo "headers: $_got" >&2; return 1; }
}

test_member_inside_a_tarball() {
  layer "$T/fx/inball.tar.gz" "x.pkg>Payload" "" "$T/o-inball"
  expect_tree "$T/o-inball"
}

# spec: src/webkit.sh lb_wk_layer -- on a case-insensitive volume, fake.framework would land inside
#       Fake.framework if the whole layer were unpacked; only the taken paths are
test_only_taken_paths_are_extracted() {
  layer "$T/fx/raw.pkg" Payload "" "$T/o-only"
  expect_tree "$T/o-only" || return 1
  [ ! -e "$T/o-only/$FW/Untaken.framework" ] && [ ! -e "$T/o-only/$FW/Fake.framework/clash" ] \
    && [ "$(ls "$T/o-only/$FW")" = Fake.framework ] || { echo "untaken paths extracted" >&2; return 1; }
}

test_a_missing_take_refuses() {
  wk lb_wk_layer "$T/fx/gzip.pkg" Payload "" "$T/o-missing" "$FW/Absent.framework"
  [ "$rc" -eq 1 ] && grep -q 'Absent.framework' "$T/err" || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

test_layer_needs_a_relative_take() {
  for _t in "" / "/$WC" .. "$FW/../.." "./$WC" "System/*" "$FW/Fake.framewor?" "$FW/[FU]*"; do
    wk lb_wk_layer "$T/fx/gzip.pkg" Payload "" "$T/o-rel" "$_t"
    [ "$rc" -eq 2 ] && [ ! -e "$T/o-rel/System" ] || { echo "take '$_t': exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
  done
  wk lb_wk_layer "$T/fx/sdk.tar.xz" "" .. "$T/o-rel" "$WC"
  [ "$rc" -eq 2 ] || { echo "root '..': exit $rc" >&2; return 1; }
  wk lb_wk_layer "$T/fx/sdk.tar.xz" "" "MacOSX10.*.sdk" "$T/o-rel" "$WC"
  [ "$rc" -eq 2 ] || { echo "root with a glob: exit $rc" >&2; return 1; }
  wk lb_wk_layer "$T/fx/outer.pkg" "inner.pk?/Payload" "" "$T/o-rel" "$WC"
  [ "$rc" -eq 2 ] || { echo "member with a glob: exit $rc" >&2; return 1; }
  wk lb_wk_layer "$T/fx/gzip.pkg" Payload "" "$T/o-rel"
  [ "$rc" -eq 2 ] && [ ! -e "$T/o-rel/System" ] || { echo "no take: exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

# spec: src/webkit.sh lb_wk_layer -- a take already in <outdir> would hide a take the layer lacks
test_layer_needs_an_empty_outdir() {
  mkdir -p "$T/o-full/$FW/Absent.framework"
  wk lb_wk_layer "$T/fx/gzip.pkg" Payload "" "$T/o-full" "$FW/Absent.framework"
  [ "$rc" -eq 2 ] && grep -q "$T/o-full" "$T/err" || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
  : > "$T/o-file"
  wk lb_wk_layer "$T/fx/gzip.pkg" Payload "" "$T/o-file" "$WC"
  [ "$rc" -eq 2 ] || { echo "a file as outdir: exit $rc" >&2; return 1; }
  mkdir -p "$T/o-empty"
  layer "$T/fx/gzip.pkg" Payload "" "$T/o-empty"
  expect_tree "$T/o-empty"
}

# spec: src/webkit.sh lb_wk_layer -- a work dir made in a subshell would be lost to the caller's trap, so the caller
#       makes it
test_layer_needs_a_work_dir() {
  rc=0
  ( LIBEXEC="$root/src"; . "$root/src/devtools.sh"; . "$root/src/webkit.sh"; _lb_ww=""
    lb_wk_layer "$T/fx/gzip.pkg" Payload "" "$T/o-noww" "$WC" ) >"$T/out" 2>"$T/err" || rc=$?
  [ "$rc" -eq 2 ] && grep -q _lb_ww "$T/err" && [ ! -e "$T/o-noww" ] && [ -z "$(ls "$T/tmp")" ] \
    || { echo "unset: exit $rc, err '$(cat "$T/err")', tmp: $(ls "$T/tmp")" >&2; return 1; }
  rc=0
  ( LIBEXEC="$root/src"; . "$root/src/devtools.sh"; . "$root/src/webkit.sh"; _lb_ww="$T/no-such-dir"
    lb_wk_layer "$T/fx/gzip.pkg" Payload "" "$T/o-noww" "$WC" ) >"$T/out" 2>"$T/err" || rc=$?
  [ "$rc" -eq 2 ] && [ ! -e "$T/no-such-dir" ] || { echo "missing dir: exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

# spec: src/webkit.sh _lb_wk_volume -- on Linux, 7-Zip opens a DMG and names every entry under the volume's name,
#       the one top-level entry, wherever the listing puts it; a stub 7zz extracts from a tree laid out that way
test_linux_dmg_with_7zip() {
  linuxbin "$T/l7z"
  ln -s "$(command -v bsdtar)" "$T/l7z/bsdtar"
  mkdir -p "$T/fx/7z/base/Fixture Base" "$T/fx/7z/meta/Fixture Meta" "$T/fx/7z/pkg"
  mktree "$T/fx/7z/base/Fixture Base"
  { echo 'not really an image'; printf koly; dd if=/dev/zero bs=508 count=1 2>/dev/null; } \
    > "$T/fx/7z/meta/Fixture Meta/Base.dmg"
  cp "$T/fx/7z/meta/Fixture Meta/Base.dmg" "$T/fx/7z/pkg/Meta.dmg"
  mkxar "$T/fx/7zdmg.pkg" "$T/fx/7z/pkg" Meta.dmg
  cat > "$T/l7z/7zz" <<EOS
#!/bin/sh
cmd="\$1"; shift
while [ \$# -gt 0 ]; do case "\$1" in -o*) out="\${1#-o}" ;; -*) ;; *) img="\$1"; shift; break ;; esac; shift; done
case "\${img##*/}" in Meta.dmg) tree="$T/fx/7z/meta" ;; *) tree="$T/fx/7z/base" ;; esac
case "\$cmd" in
  l) (cd "\$tree" && find . ! -name . | sed 's|^\./||' | awk '{ n = gsub("/", "/"); print n "\t" \$0 }' \
       | sort -k1,1nr | cut -f2- | while IFS= read -r p; do printf 'Path = %s\nFolder = -\n\n' "\$p"; done) ;;
  x) for p; do mkdir -p "\$out/\$(dirname "\$p")"; [ ! -e "\$tree/\$p" ] || cp -RP "\$tree/\$p" "\$out/\$p"; done ;;
esac
EOS
  chmod 755 "$T/l7z/7zz"
  "$T/l7z/7zz" l -ba -slt "$T/fx/7z/pkg/Meta.dmg" | head -n 1 | grep -q / \
    || { echo "the stub listing does not put a nested entry first" >&2; return 1; }
  rc=0
  ( PATH="$T/l7z"; LIBEXEC="$root/src"; . "$root/src/devtools.sh"; . "$root/src/webkit.sh"
    _lb_ww="$(lb_dt_workdir webkit)"; trap 'lb_wk_cleanup' EXIT
    lb_wk_layer "$T/fx/7zdmg.pkg" "Meta.dmg>Base.dmg" "" "$T/o-7z" "$FW/Fake.framework" "$WC" ) \
    >"$T/out" 2>"$T/err" || rc=$?
  expect_tree "$T/o-7z"
}

test_an_unknown_container_refuses() {
  echo 'not a container' > "$T/fx/junk.pkg"
  wk lb_wk_layer "$T/fx/junk.pkg" Payload "" "$T/o-junk" "$WC"
  [ "$rc" -eq 1 ] && grep -q 'junk.pkg' "$T/err" || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

test_layer_leaves_no_scratch_behind() {
  rc=0
  ( LIBEXEC="$root/src"; . "$root/src/devtools.sh"; . "$root/src/webkit.sh"
    _lb_ww="$(lb_dt_workdir webkit)"
    lb_wk_layer "$T/fx/gzip.pkg" Payload "" "$_lb_ww/l1" "$WC" || exit 1
    [ "$(ls "$_lb_ww")" = l1 ] || { echo "work dir holds: $(ls "$_lb_ww")" >&2; exit 1; }
    lb_wk_cleanup && lb_wk_cleanup && [ ! -d "$_lb_ww" ] && [ -z "$_lb_ww" ] ) >"$T/out" 2>"$T/err" || rc=$?
  [ "$rc" -eq 0 ] && [ -z "$(ls "$T/tmp")" ] || { echo "exit $rc, err '$(cat "$T/err")', tmp: $(ls "$T/tmp")" >&2; return 1; }
}

# spec: src/webkit.sh lb_wk_cleanup -- TERM while both images are attached: the trap detaches them and
#       removes the work dir
test_interrupt_detaches_and_cleans() {
  is_darwin || { echo "skip: test_interrupt_detaches_and_cleans needs hdiutil" >&2; return 0; }
  mkdmg
  mkdir -p "$T/slow" "$T/itmp"
  rm -f "$T/attached"
  # spec: src/webkit.sh lb_wk_layer -- ditto copies the taken paths out of the attached volume: a slow one holds
  #       the run there while the test interrupts it
  cat > "$T/slow/ditto" <<EOS
#!/bin/sh
: > "$T/attached"
sleep 3
exec /usr/bin/ditto "\$@"
EOS
  chmod 755 "$T/slow/ditto"
  ( PATH="$T/slow:$PATH"; TMPDIR="$T/itmp"; LIBEXEC="$root/src"
    . "$root/src/devtools.sh"; . "$root/src/webkit.sh"
    _lb_ww="$(lb_dt_workdir webkit)"
    trap 'lb_wk_cleanup' EXIT
    trap 'exit 1' HUP INT TERM
    lb_wk_layer "$T/fx/dmg.pkg" "Meta.dmg>Base.dmg" "" "$T/o-int" "$WC" ) >"$T/out" 2>"$T/err" &
  _pid=$!
  _n=0
  while [ ! -f "$T/attached" ] && [ "$_n" -lt 60 ]; do sleep 1; _n=$((_n + 1)); done
  _during="$(attached "$Tp/itmp/longboat-webkit." | wc -l | tr -d ' ')"
  kill -TERM "$_pid"
  _rc=0
  wait "$_pid" || _rc=$?
  [ "$_during" -eq 2 ] || { echo "expected 2 images attached mid-way, saw $_during" >&2; return 1; }
  [ "$_rc" -eq 1 ] || { echo "the interrupted run exited $_rc, not through its trap" >&2; return 1; }
  [ -z "$(attached "$Tp/")" ] || { echo "an image is still attached: $(attached "$Tp/")" >&2; return 1; }
  [ -z "$(ls "$T/itmp" | grep '^longboat-webkit\.' || true)" ] || { echo "left in TMPDIR: $(ls "$T/itmp")" >&2; return 1; }
}

# spec: tests/devtools-test.sh -- a PATH of the system's own tools, as links, without bsdtar or 7-Zip, and a uname
#       stub saying Linux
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

# spec: src/webkit.sh lb_wk_layer -- on Linux, fetch needs bsdtar, and 7z or 7zz when a layer opens a DMG
test_linux_without_bsdtar_refuses() {
  linuxbin "$T/nobsd"
  rc=0
  ( PATH="$T/nobsd"; LIBEXEC="$root/src"; . "$root/src/devtools.sh"; . "$root/src/webkit.sh"; trap 'lb_wk_cleanup' EXIT
    _lb_ww="$(lb_dt_workdir webkit)"; lb_wk_layer "$T/fx/gzip.pkg" Payload "" "$T/o-nobsd" "$WC" ) >"$T/out" 2>"$T/err" || rc=$?
  [ "$rc" -eq 1 ] && grep -q bsdtar "$T/err" || { echo "no bsdtar: exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
  linuxbin "$T/no7z"
  ln -s "$(command -v bsdtar)" "$T/no7z/bsdtar"
  { echo 'not really an image'; printf koly; dd if=/dev/zero bs=508 count=1 2>/dev/null; } > "$T/fx/fake.dmg"
  rc=0
  ( PATH="$T/no7z"; LIBEXEC="$root/src"; . "$root/src/devtools.sh"; . "$root/src/webkit.sh"; trap 'lb_wk_cleanup' EXIT
    _lb_ww="$(lb_dt_workdir webkit)"; lb_wk_layer "$T/fx/fake.dmg" "" "" "$T/o-no7z" "$WC" ) >"$T/out" 2>"$T/err" || rc=$?
  [ "$rc" -eq 1 ] && grep -q 7z "$T/err" || { echo "no 7z: exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

tab="$(printf '\t')"
mkdir -p "$T/wk/webkit9537-78-2"
cat > "$T/wk/webkit9537-78-2/recipe" <<EOS
# a recipe, as webkit/<short>/recipe holds one
   # an indented comment

layer  RecoveryHDUpdate.pkg   RecoveryHDMeta.dmg>BaseSystem.dmg  no-macho
take System/Library/Frameworks/WebKit.framework
take${tab}Library/Widgets/Web Clip.wdgt${tab}
drop${tab}Library/Widgets/Web Clip.wdgt/Contents/MacOS/WebClip${tab}${tab}Safari 9.1.3 supplies it
drop System/Library/Frameworks/WebKit.framework/WebKit   superseded #2 later
drop   Library/Widgets/Web Clip.wdgt/Contents/Resources/x${tab}spaces after drop, a tab later
layer OSXUpdCombo10.9.5.pkg OSXUpdCombo10.9.5.pkg/Payload
layer Plain.pkg no-macho
layer sdk.tar.xz
root MacOSX10.6.sdk
note headers are 533.x, older than the binaries
EOS

test_recipe_normalizes() {
  LONGBOAT_WEBKIT_DIR="$T/wk" wk lb_wk_recipe webkit9537-78-2
  _want="$(cat <<EOS
layer${tab}RecoveryHDUpdate.pkg${tab}RecoveryHDMeta.dmg>BaseSystem.dmg${tab}no-macho
take${tab}System/Library/Frameworks/WebKit.framework
take${tab}Library/Widgets/Web Clip.wdgt
drop${tab}Library/Widgets/Web Clip.wdgt/Contents/MacOS/WebClip${tab}Safari 9.1.3 supplies it
drop${tab}System/Library/Frameworks/WebKit.framework/WebKit${tab}superseded #2 later
drop${tab}Library/Widgets/Web Clip.wdgt/Contents/Resources/x${tab}spaces after drop, a tab later
layer${tab}OSXUpdCombo10.9.5.pkg${tab}OSXUpdCombo10.9.5.pkg/Payload${tab}
layer${tab}Plain.pkg${tab}${tab}no-macho
layer${tab}sdk.tar.xz${tab}${tab}
root${tab}MacOSX10.6.sdk
note${tab}headers are 533.x, older than the binaries
EOS
)"
  [ "$rc" -eq 0 ] && [ "$(cat "$T/out")" = "$_want" ] \
    || { echo "exit $rc, err '$(cat "$T/err")', out:" >&2; cat "$T/out" >&2; return 1; }
}

test_recipe_refuses_a_bad_line() {
  mkdir -p "$T/bad/a" "$T/bad/b" "$T/bad/c" "$T/bad/d" "$T/bad/e" "$T/bad/f"
  printf 'layer x.pkg\nfetch everything\n' > "$T/bad/a/recipe"
  printf 'take System\n' > "$T/bad/b/recipe"
  printf 'layer x.pkg a>b no-macho extra\n' > "$T/bad/c/recipe"
  printf 'layer x.pkg\ntake\n' > "$T/bad/d/recipe"
  # spec: src/webkit.sh lb_wk_recipe -- a path with a space on a line without tabs is a mistake, not two fields
  printf 'layer x.pkg\ntake Library/Widgets/Web Clip.wdgt\n' > "$T/bad/e/recipe"
  printf 'layer x.pkg\ndrop\tLibrary/Widgets/Web Clip.wdgt/WebClip\n' > "$T/bad/f/recipe"
  for _s in a b c d e f; do
    LONGBOAT_WEBKIT_DIR="$T/bad" wk lb_wk_recipe "$_s"
    [ "$rc" -eq 1 ] && [ ! -s "$T/out" ] && grep -q "$T/bad/$_s/recipe" "$T/err" \
      || { echo "$_s: exit $rc, out '$(cat "$T/out")', err '$(cat "$T/err")'" >&2; return 1; }
  done
  LONGBOAT_WEBKIT_DIR="$T/bad" wk lb_wk_recipe none
  [ "$rc" -eq 1 ] && grep -q 'no recipe' "$T/err" || { echo "missing: exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

for t in test_recipe_normalizes test_recipe_refuses_a_bad_line \
  test_flat_pkg_gzip_payload test_nested_component_bzip2_payload test_dmg_in_pkg test_tar_root test_tarball_appledouble_is_metadata \
  test_member_inside_a_tarball test_only_taken_paths_are_extracted test_a_missing_take_refuses \
  test_layer_needs_a_relative_take test_layer_needs_an_empty_outdir test_layer_needs_a_work_dir \
  test_an_unknown_container_refuses test_layer_leaves_no_scratch_behind test_interrupt_detaches_and_cleans \
  test_linux_without_bsdtar_refuses test_linux_dmg_with_7zip; do
  check "$t"
done
exit "$fail"
