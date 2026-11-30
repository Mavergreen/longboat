#!/bin/sh
# platform: macOS-only -- makes real pkgs through shipyard's stevedore seams and reads them with the real pkgutil
# spec: src/webkit.sh lb_webkit_install, lb_wk_uninstall -- longboat webkit install fetches and assembles a set as fetch
#       does (tests/webkit-fetch-test.sh), then builds its pkg as a Mavergreen product under
#       /usr/local/mavergreen/<short>, adds the install floor, and hands it to Apple's installer, or with
#       --pkg-only DIR leaves the pkg there; uninstall by OS hands the product to the mavergreen helper. The
#       fixture set is tests/lib/webkit-fixture.sh's. Stub id and installer stand in, and a stub pkgutil answers the
#       signature check and leaves the rest to the real one, so nothing here needs root.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
. "$root/tests/lib/webkit-fixture.sh"

LONGBOAT_VERSION=20261129.1
LONGBOAT_ROOT="$T/root space"
STEVEDORE_CACHE="$T/stevedore"
export LONGBOAT_VERSION LONGBOAT_ROOT STEVEDORE_CACHE

# spec: stubs. pkgutil: --check-signature says "signed Apple Software", and the rest is the real one (bin/real);
#       id says 0 (bin/root); installer logs its arguments and succeeds (bin/stubs); the mavergreen helper logs its
#       arguments (usr/local/bin/mavergreen under LONGBOAT_ROOT)
mkdir -p "$T/bin/real" "$T/bin/root" "$LONGBOAT_ROOT/usr/local/bin"
cat > "$T/bin/real/pkgutil" <<'EOS'
#!/bin/sh
case "$1" in
  --check-signature) printf 'Package "%s":\n   Status: signed Apple Software\n' "$2"; exit 0 ;;
esac
exec /usr/sbin/pkgutil "$@"
EOS
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s/installer.log"\necho "installer: The install was successful."\n' "$T" > "$T/bin/stubs/installer"
printf '#!/bin/sh\necho 0\n' > "$T/bin/root/id"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s/helper.log"\n' "$T" > "$LONGBOAT_ROOT/usr/local/bin/mavergreen"
chmod 755 "$T"/bin/*/* "$LONGBOAT_ROOT/usr/local/bin/mavergreen"

check() {
  if "$@"; then echo "ok: $1"; else echo "FAIL: $1" >&2; fail=1; fi
}

# spec: src/webkit.sh lb_webkit_install -- wi <PATH prefix> <args...>: longboat webkit with the stubs after the prefix, its exit status in $rc
wi() { _p="$1"; shift; rc=0; : > "$T/installer.log"; : > "$T/helper.log"
  PATH="$_p${_p:+:}$T/bin/real:$T/bin/stubs:$PATH" sh "$LB" webkit "$@" >"$T/out" 2>"$T/err" || rc=$?; }
said() { echo "exit $rc, out '$(cat "$T/out")', err '$(tail -n 20 "$T/err")'" >&2; }
no_work_dir() {
  [ -z "$(ls -A "$TMPDIR" | grep '^longboat-webkit\.' || true)" ] || { echo "a work dir is left: $(ls -A "$TMPDIR")" >&2; return 1; }
}

test_pkg_only_builds_webkit_pkg() {
  wi "$T/bin/user" install 10.9 --pkg-only "$T/dist space"
  pkg="$T/dist space/$SHORT-20261129.1.pkg"
  [ "$rc" -eq 0 ] && [ "$(tail -n 1 "$T/out")" = "$pkg" ] || { said; return 1; }
  rm -rf "$T/expanded"
  pkgutil --expand "$pkg" "$T/expanded" || return 1
  comp="$(grep -l "dev\.mavergreen\.longboat\.$SHORT" "$T"/expanded/*.pkg/PackageInfo | head -1)"
  [ -n "$comp" ] || { echo "no component with the identifier dev.mavergreen.longboat.$SHORT" >&2; return 1; }
  # platform: a newer macOS's pkgutil --payload-files lists only a distribution's first component, the base
  files="$(gzip -dc "$(dirname "$comp")/Payload" | cpio -it 2>/dev/null)" || return 1
  base="./usr/local/mavergreen/$SHORT"
  for f in "$base/$FW/Fake.framework/Versions/A/Fake" "$base/$WC/clip.js" "$base/MANIFEST" "$base/mavergreen.plist"; do
    printf '%s\n' "$files" | grep -qxF "$f" || { echo "no $f in: $files" >&2; return 1; }
  done
  grep -q "WebKit 9537.78.2 (installed by Longboat)" "$T/expanded/Distribution" || { echo "no pkg title in Distribution" >&2; return 1; }
  for s in "[1/8] checking free space" "[2/8] fetching 2 files" "[3/8] checking Apple's signatures" \
    "[4/8] unpacking layer 2 of 2" "[5/8] checking every file against the manifest" "[6/8] writing MANIFEST" \
    "[7/8] building the WebKit pkg" "[8/8] adding the install floor"; do
    grep -qF "$s" "$T/err" || { echo "no step '$s' in: $(cat "$T/err")" >&2; return 1; }
  done
  [ ! -s "$T/installer.log" ] && no_work_dir
}

test_install_needs_root() {
  wi "$T/bin/user" install 10.9
  [ "$rc" -eq 2 ] && grep -qF 'installing WebKit 9537.78.2 needs root: sudo longboat webkit install 10.9' "$T/err" \
    && [ ! -s "$T/out" ] || { said; return 1; }
  wi "$T/bin/user" install 9537.78.2
  [ "$rc" -eq 2 ] && grep -qF 'needs root: sudo longboat webkit install 9537.78.2' "$T/err" || { said; return 1; }
}

test_install_prints_the_path() {
  wi "$T/bin/root" install 10.9
  [ "$rc" -eq 0 ] && [ "$(cat "$T/out")" = "/usr/local/mavergreen/$SHORT" ] || { said; return 1; }
  grep -q -- "-pkg .*$SHORT-20261129.1.pkg -target /" "$T/installer.log" || { echo "installer: $(cat "$T/installer.log")" >&2; return 1; }
  grep -qF "[9/9] installing" "$T/err" && no_work_dir
}

test_install_failure_cleans_up() {
  printf '#!/bin/sh\necho "installer: failed" >&2\nexit 1\n' > "$T/bin/root/installer"
  chmod 755 "$T/bin/root/installer"
  wi "$T/bin/root" install 10.9
  rm -f "$T/bin/root/installer"
  [ "$rc" -eq 1 ] && [ ! -s "$T/out" ] || { said; return 1; }
  no_work_dir
}

test_install_usage() {
  wi "$T/bin/root" install
  [ "$rc" -eq 2 ] && grep -q 'usage: longboat webkit' "$T/err" || { said; return 1; }
  wi "$T/bin/root" install 10.9 --bogus
  [ "$rc" -eq 2 ] && grep -q 'usage: longboat webkit' "$T/err" || { said; return 1; }
  wi "$T/bin/root" install 10.8
  [ "$rc" -eq 2 ] && grep -q "offered: 9537.78.2 (10.9)" "$T/err" || { said; return 1; }
}

test_install_by_version() {
  wi "$T/bin/root" install 9537.78.2 --pkg-only "$T/dist ver"
  [ "$rc" -eq 0 ] && [ -f "$T/dist ver/$SHORT-20261129.1.pkg" ] || { said; return 1; }
}

test_uninstall_by_os() {
  mkdir -p "$LONGBOAT_ROOT/usr/local/mavergreen/$SHORT"
  : > "$LONGBOAT_ROOT/usr/local/mavergreen/$SHORT/mavergreen.plist"
  wi "$T/bin/root" uninstall 10.9
  [ "$rc" -eq 0 ] && [ "$(cat "$T/helper.log")" = "uninstall $SHORT" ] || { said; echo "helper: $(cat "$T/helper.log")" >&2; return 1; }
  wi "$T/bin/root" uninstall 9537.78.2
  [ "$rc" -eq 0 ] && [ "$(cat "$T/helper.log")" = "uninstall $SHORT" ] || { said; echo "helper: $(cat "$T/helper.log")" >&2; return 1; }
}

for t in test_pkg_only_builds_webkit_pkg test_install_needs_root test_install_prints_the_path \
  test_install_failure_cleans_up test_install_usage test_install_by_version test_uninstall_by_os; do
  check "$t"
done
exit "$fail"
