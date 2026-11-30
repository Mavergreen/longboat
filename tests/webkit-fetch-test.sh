#!/bin/sh
# platform: host-agnostic
# spec: src/webkit.sh lb_webkit_fetch, lb_wk_assemble -- longboat webkit fetch downloads a set's files against their
#       pins, checks Apple's signature on each pkg until the certificate's expiry, unpacks and overlays the recipe's
#       layers in a work dir its trap removes, checks the tree against the set's manifest, and hands it over as
#       DIR/<short> with a MANIFEST. The fixture set is two pkgs built here and served from file://; its pins,
#       recipe and manifest are written here. Stub pkgutil, date, df, id and uname stand in, so nothing needs root.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
. "$root/tests/lib/webkit-fixture.sh"

check() {
  if "$@"; then echo "ok: $1"; else echo "FAIL: $1" >&2; fail=1; fi
}

# spec: src/webkit.sh lb_webkit_fetch -- wf <PATH prefix> <args...>: longboat webkit with the stubs after the prefix, its exit status in $rc
wf() { _p="$1"; shift; rc=0; rm -f "$T/pkgutil.log"
  PATH="$_p${_p:+:}$T/bin/stubs:$PATH" sh "$LB" webkit "$@" >"$T/out" 2>"$T/err" || rc=$?; }
said() { echo "exit $rc, out '$(cat "$T/out")', err '$(cat "$T/err")'" >&2; }
# platform: an interrupted fetch stops its step's processes before killing them; where the shell's process group
#           is one the kernel treats as orphaned (a CI runner's), stopped members draw a SIGHUP to the whole group,
#           this test included, so a backgrounded fetch gets a group of its own; the exec keeps $! the fetch's pid
own_group() { exec perl -e 'setpgrp(0, 0); exec @ARGV or die "exec $ARGV[0]: $!\n"' -- "$@"; }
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

# spec: src/webkit.sh _lb_wk_write_manifest -- MANIFEST names the OS as Apple did: Mac OS X through 10.7, OS X after
test_manifest_names_the_os_as_apple_did() {
  mkdir -p "$T/mf/tree"
  printf 'note\tx\n' > "$T/mf/recipe"
  for _o in "10.6:Mac OS X 10.6" "10.7:Mac OS X 10.7" "10.9:OS X 10.9"; do
    ( LIBEXEC="$root/src"; . "$root/src/devtools.sh"; . "$root/src/webkit.sh"
      _lb_wk_write_manifest 9537.78.2 "$SHORT" "${_o%%:*}" "$T/mf/tree" "$T/mf/recipe" ) || return 1
    head -n 1 "$T/mf/tree/MANIFEST" | grep -q "for ${_o#*:}, " || { echo "MANIFEST: $(head -n 1 "$T/mf/tree/MANIFEST")" >&2; return 1; }
  done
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
  own_group env PATH="$T/bin/block:$T/bin/stubs:$PATH" sh "$LB" webkit fetch 10.9 --into "$T/d13" >"$T/out" 2>"$T/err" &
  _pid=$!
  _n=0
  while [ ! -s "$T/blocked" ] && [ "$_n" -lt 300 ]; do sleep 0.1 2>/dev/null || sleep 1; _n=$((_n + 1)); done
  [ -s "$T/blocked" ] || { kill "$_pid" 2>/dev/null; echo "the fetch never reached a layer: $(cat "$T/err")" >&2; return 1; }
  grep -q 'unpacking layer 1 of 2' "$T/err" || { kill "$_pid"; echo "blocked outside a layer step: $(cat "$T/err")" >&2; return 1; }
  kill -s TERM "$_pid"
  rc=0
  wait "$_pid" || rc=$?
  [ "$rc" -ne 0 ] || { said; return 1; }
  # platform: a killed worker no one has reaped yet (where PID 1 does not reap orphans) is a zombie, which kill -0
  #           still finds; BSD and procps ps both print its state as Z
  _st=$(ps -o stat= -p "$(cat "$T/blocked")" 2>/dev/null || true)
  case "$_st" in ""|Z*) ;; *) echo "the layer's worker outlived the fetch (state $_st)" >&2; return 1 ;; esac
  [ ! -e "$T/d13/$SHORT" ] && [ -z "$(ls -A "$T/d13" | grep -v '^cache$' || true)" ] \
    || { echo "left in $T/d13: $(ls -A "$T/d13")" >&2; return 1; }
  no_work_dir
}

# spec: src/webkit.sh lb_wk_overlay, lb_wk_manifest, lb_wk_check -- an interrupt in step 4 (the overlay's find) or in
#       step 5 (the check's manifest, whose find -perm blocks) leaves none of their scratch in $TMPDIR: it is made in the work dir,
#       which the trap removes
test_interrupt_leaves_no_scratch() {
  mkdir -p "$T/bin/blockfind"
  cat > "$T/bin/blockfind/find" <<EOS
#!/bin/sh
case "\$*" in
  *"\$BLOCK_ON"*) echo \$\$ > "$T/blocked2"; exec sleep 60 ;;
esac
exec /usr/bin/find "\$@"
EOS
  chmod 755 "$T/bin/blockfind/find"
  wf "" fetch 10.9 --into "$T/d14"
  [ "$rc" -eq 0 ] || { said; return 1; }
  for _on in '! -name .' '-perm'; do
    rm -rf "$T/d14/$SHORT" "$T/blocked2"
    own_group env BLOCK_ON="$_on" PATH="$T/bin/blockfind:$T/bin/stubs:$PATH" sh "$LB" webkit fetch 10.9 --into "$T/d14" >"$T/out" 2>"$T/err" &
    _pid=$!
    _n=0
    while [ ! -s "$T/blocked2" ] && [ "$_n" -lt 300 ]; do sleep 0.1 2>/dev/null || sleep 1; _n=$((_n + 1)); done
    [ -s "$T/blocked2" ] || { kill "$_pid" 2>/dev/null; echo "never reached find $_on: $(cat "$T/err")" >&2; return 1; }
    kill -s TERM "$_pid"
    wait "$_pid" || :
    [ -z "$(ls -A "$TMPDIR" | grep '^longboat-' || true)" ] || { echo "after an interrupt at find $_on, left in TMPDIR: $(ls -A "$TMPDIR")" >&2; return 1; }
  done
}

# spec: src/webkit.sh lb_webkit_fetch -- on Linux a recipe with a layer that opens a member of a member (10.9's
#       RecoveryHDMeta.dmg>BaseSystem.dmg, the only disk image) needs 7z or 7zz, which is checked before a download;
#       10.6's recipe has no such layer and needs neither
test_linux_without_7z_refuses_before_download() {
  linuxbin "$T/no7z"
  ln -s "$(command -v bsdtar)" "$T/no7z/bsdtar"
  mkdir -p "$T/wk7z/$SHORT"
  sed 's#^layer Base.pkg Payload no-macho#layer Base.pkg Meta.dmg>Base.dmg no-macho#' "$T/wk/$SHORT/recipe" > "$T/wk7z/$SHORT/recipe"
  grep -q 'Meta.dmg>Base.dmg' "$T/wk7z/$SHORT/recipe" || { echo "the recipe has no chain" >&2; return 1; }
  rc=0
  LONGBOAT_WEBKIT_DIR="$T/wk7z" PATH="$T/no7z" /bin/sh "$LB" webkit fetch 10.9 --into "$T/d15" >"$T/out" 2>"$T/err" || rc=$?
  [ "$rc" -eq 1 ] && grep -q '7z or 7zz' "$T/err" && [ -z "$(ls -A "$T/d15/cache" 2>/dev/null)" ] || { said; return 1; }
  ( LIBEXEC="$root/src"; LONGBOAT_WEBKIT_DIR="$root/webkit"; . "$root/src/devtools.sh"; . "$root/src/webkit.sh"
    _lb_wk_needs_7z webkit9537-78-2 && ! _lb_wk_needs_7z webkit6534-59-10 ) || { echo "the real recipes: 10.9 should need 7z, 10.6 not" >&2; return 1; }
}

# spec: src/webkit.sh _lb_wk_needs_7z -- decided by name before the download: a layer needs 7-Zip off a Mac when its
#       pinned file or any member of its chain ends in .dmg, whatever the case; a chain with no .dmg does not
test_needs_7z_is_decided_by_dmg_names() {
  mkdir -p "$T/wkn"
  _n=0
  for _c in "yes:layer X.pkg Meta.dmg Payload" "yes:layer X.dmg" "yes:layer X.pkg Outer.pkg>Inner.DMG" \
    "no:layer X.pkg Outer.pkg>Inner.pkg" "no:layer X.pkg Payload" "no:layer X.pkg Dist.pkg>Inner.pkg>Payload"; do
    _n=$((_n + 1)); _want="${_c%%:*}"; _line="${_c#*:}"
    case "$_line" in "layer X.pkg Meta.dmg Payload") _line="layer X.pkg Meta.dmg" ;; esac
    mkdir -p "$T/wkn/s$_n"
    printf '%s\n' "$_line" > "$T/wkn/s$_n/recipe"
    _got=no
    ( LIBEXEC="$root/src"; LONGBOAT_WEBKIT_DIR="$T/wkn"; . "$root/src/devtools.sh"; . "$root/src/webkit.sh"
      _lb_wk_needs_7z "s$_n" ) && _got=yes
    [ "$_got" = "$_want" ] || { echo "'$_line': want $_want, got $_got" >&2; return 1; }
  done
}

test_uninstall_resolves_the_os() {
  wf "$T/bin/darwin:$T/bin/user" uninstall 10.9
  [ "$rc" -eq 2 ] && grep -q 'removing WebKit 9537.78.2 needs root: sudo longboat webkit uninstall 10.9' "$T/err" || { said; return 1; }
  wf "$T/bin/darwin:$T/bin/user" uninstall 9537.78.2
  [ "$rc" -eq 2 ] && grep -q 'needs root: sudo longboat webkit uninstall 9537.78.2' "$T/err" || { said; return 1; }
  wf "$T/bin/darwin:$T/bin/user" uninstall 10.8
  [ "$rc" -eq 2 ] && grep -q "offered: 9537.78.2 (10.9)" "$T/err" || { said; return 1; }
}

for t in test_fetch_assembles_into_dir test_manifest_names_the_os_as_apple_did test_fetch_by_os test_fetch_bad_sha_refuses test_fetch_manifest_mismatch_cleans_up \
  test_signature_before_expiry test_signature_after_expiry test_space_checked_before_download test_cached_files_are_reused \
  test_fetch_defaults_to_the_current_dir test_fetch_refuses_an_existing_set test_fetch_usage test_linux_without_bsdtar_refuses_before_download \
  test_interrupt_cleans_up test_interrupt_leaves_no_scratch test_linux_without_7z_refuses_before_download test_needs_7z_is_decided_by_dmg_names test_uninstall_resolves_the_os; do
  check "$t"
done
exit "$fail"
