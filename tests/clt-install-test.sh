#!/bin/sh
# platform: macOS-only -- makes real pkgs with pkgbuild, builds real pkgs through shipyard's stevedore seams and
#           reads them with pkgutil
# spec: src/clt.sh lb_clt_install -- as a product, the Command Line Tools install under
#       /usr/local/mavergreen/clt6-2/CommandLineTools from Apple's CLTools_Executables pkg alone; with --system,
#       Apple's own pkgs go to Apple's installer unmodified, once every one has passed its pin and Apple's
#       signature, and never over a Command Line Tools already installed unless --reinstall. A stub pkgutil
#       stands in for Apple's signature and receipts, which a fixture cannot carry; stub id, sw_vers and
#       installer stand in, so nothing here needs root.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
LB="$root/src/longboat"
: "${SHIPYARD_SCRIPTS:=/usr/local/mavergreen/shipyard/share/cmake/MavericksShipyard/scripts}"

T=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/longboat-clt.XXXXXX")" && pwd)
trap 'rm -rf "$T"' EXIT
fail=0
# spec: the cache, work and output paths may hold spaces; pin URLs may not (tests/devtools-pins-test.sh)
mkdir -p "$T/tmp space"
TMPDIR="$T/tmp space"
export TMPDIR

if [ -z "${LONGBOAT_SHIPYARD_DIR:-}" ]; then
  (cd "$root" && sh build/shipyard-scripts.sh extract "$(cat components/shipyard/version)" "$T/shipyard") >/dev/null \
    || { echo "FAIL: cannot extract the pinned shipyard" >&2; exit 1; }
  LONGBOAT_SHIPYARD_DIR="$T/shipyard"
fi
export LONGBOAT_SHIPYARD_DIR

# spec: 2026-11-29-longboat-xcode-design -- the fixtures: Apple's two pkgs' shapes, pinned by their real sha256
mkdir -p "$T/exe/Library/Developer/CommandLineTools/usr/bin" "$T/dev/usr/include" "$T/served" "$T/pins" "$T/bin/stubs" "$T/bin/user" "$T/bin/v1015" \
  "$T/bin/before" "$T/bin/after"
printf '#!/bin/sh\necho clang\n' > "$T/exe/Library/Developer/CommandLineTools/usr/bin/clang"
chmod 755 "$T/exe/Library/Developer/CommandLineTools/usr/bin/clang"
# spec: src/devtools.sh lb_dt_unlink -- Apple's CLTools payload holds hard links (flex++.1 and flex.1), which the
#       family's pkg builder refuses
ln "$T/exe/Library/Developer/CommandLineTools/usr/bin/clang" "$T/exe/Library/Developer/CommandLineTools/usr/bin/clang++"
echo "int printf(const char *, ...);" > "$T/dev/usr/include/stdio.h"
pkgbuild --quiet --root "$T/exe" --identifier com.apple.pkg.CLTools_Executables --version 6.2 --install-location / "$T/served/CLTools_Executables_OSX109.pkg"
pkgbuild --quiet --root "$T/dev" --identifier com.apple.pkg.DevSDK_OSX109 --version 6.2 --install-location / "$T/served/DevSDK_OSX109.pkg"
row() { printf '6.2\tclt6-2\t%s\tfile://%s\t%s\t%s\t100000\t10.9\n' "$1" "$T/served/$1.pkg" \
  "$(shasum -a 256 < "$T/served/$1.pkg" | cut -c1-64)" "$(wc -c < "$T/served/$1.pkg" | tr -d ' ')"; }
{ row CLTools_Executables_OSX109; row DevSDK_OSX109; } > "$T/pins/clt.tsv"
echo "clt6-2 dev.mavergreen.longboat.clt6-2 longboat" > "$T/registry"

# spec: 2026-11-29-longboat-xcode-design -- stubs. pkgutil: --check-signature, logged to $T/sig.log, says "signed Apple Software"
#       unless the pkg's basename is in $T/sigfail; --pkg-info com.apple.pkg.CLTools_Executables answers from $T/existing-clt when it exists; the rest is the real one.
cat > "$T/bin/stubs/pkgutil" <<EOS
#!/bin/sh
case "\$1" in
  --check-signature)
    printf '%s\n' "\$2" >> "$T/sig.log"
    if grep -qxF "\$(basename "\$2")" "$T/sigfail" 2>/dev/null; then
      printf 'Package "%s":\n   Status: no signature\n' "\$(basename "\$2")"; exit 1
    fi
    printf 'Package "%s":\n   Status: signed Apple Software\n' "\$(basename "\$2")"; exit 0 ;;
  --pkg-info)
    [ -f "$T/existing-clt" ] && [ "\$2" = com.apple.pkg.CLTools_Executables ] && { cat "$T/existing-clt"; exit 0; }
    echo "No receipt for '\$2' found at '/'." >&2; exit 1 ;;
esac
exec /usr/sbin/pkgutil "\$@"
EOS
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s/installer.log"\necho "installer: The install was successful."\n' "$T" > "$T/bin/stubs/installer"
printf '#!/bin/sh\necho 0\n' > "$T/bin/stubs/id"
printf '#!/bin/sh\necho 10.9.5\n' > "$T/bin/stubs/sw_vers"
printf '#!/bin/sh\necho 501\n' > "$T/bin/user/id"
printf '#!/bin/sh\necho 10.15.7\n' > "$T/bin/v1015/sw_vers"
# spec: src/devtools.sh lb_dt_signatures -- date says today, +%Y-%m-%d, is 2028-01-01 (bin/before) or 2029-04-14 (bin/after)
real_date="$(command -v date)"
for d in before:2028-01-01 after:2029-04-14; do
  printf '#!/bin/sh\ncase "$*" in *+%%Y-%%m-%%d*) echo %s ;; *) exec "%s" "$@" ;; esac\n' "${d#*:}" "$real_date" > "$T/bin/${d%%:*}/date"
done
chmod 755 "$T"/bin/*/*

LONGBOAT_PINS_DIR="$T/pins"
MAVERGREEN_PRODUCT_NAMES="$T/registry"
LONGBOAT_VERSION=20261129.1
LONGBOAT_ROOT="$T/root space"
STEVEDORE_CACHE="$T/stevedore"
export LONGBOAT_PINS_DIR MAVERGREEN_PRODUCT_NAMES LONGBOAT_VERSION LONGBOAT_ROOT STEVEDORE_CACHE

check() {
  if "$@"; then echo "ok: $1"; else echo "FAIL: $1" >&2; fail=1; fi
}

# spec: 2026-11-29-longboat-xcode-design -- ci <PATH prefix> <args...>: longboat clt install with the stubs after the prefix, its exit status in $rc
ci() { _p="$1"; shift; rc=0; rm -f "$T/installer.log"; : > "$T/installer.log"
  PATH="$_p:$T/bin/stubs:$PATH" sh "$LB" clt install "$@" >"$T/out" 2>"$T/err" || rc=$?; }
fresh() { rm -f "$T/sigfail" "$T/existing-clt" "$T/sig.log"; }
said() { echo "exit $rc, out '$(cat "$T/out")', err '$(tail -n 10 "$T/err")'" >&2; }
# spec: src/devtools.sh lb_dt_signatures -- one_expiry_note: the run noted, once, that the signature check was skipped for the 2029-04-14 expiry, and never asked pkgutil
one_expiry_note() {
  [ "$(grep -c 'skipped' "$T/err")" -eq 1 ] && grep 'skipped' "$T/err" | grep -q '2029-04-14' \
    || { echo "want one note naming the expiry: $(cat "$T/err")" >&2; return 1; }
  [ ! -s "$T/sig.log" ] || { echo "pkgutil was asked after the expiry: $(cat "$T/sig.log")" >&2; return 1; }
}

test_pkg_only_builds_clt_pkg() {
  fresh
  ci "$T/bin/user" 6.2 --pkg-only "$T/dist space"
  [ "$rc" -eq 0 ] && [ "$(tail -n 1 "$T/out")" = "$T/dist space/clt6-2-20261129.1.pkg" ] \
    || { echo "exit $rc, out '$(cat "$T/out")', err '$(tail -n 20 "$T/err")'" >&2; return 1; }
  rm -rf "$T/expanded"
  pkgutil --expand "$T/dist space/clt6-2-20261129.1.pkg" "$T/expanded" || return 1
  comp="$(grep -l 'dev\.mavergreen\.longboat\.clt6-2' "$T"/expanded/*.pkg/PackageInfo | head -1)"
  files="$(gzip -dc "$(dirname "$comp")/Payload" | cpio -it 2>/dev/null)"
  printf '%s\n' "$files" | grep -qx './usr/local/mavergreen/clt6-2/CommandLineTools/usr/bin/clang' \
    || { echo "payload: $files" >&2; return 1; }
  stray="$(printf '%s\n' "$files" | grep -v -e '^\.$' -e '^\./usr$' -e '^\./usr/local$' \
    -e '^\./usr/local/mavergreen$' -e '^\./usr/local/mavergreen/clt6-2\(/\|$\)' || true)"
  [ -z "$stray" ] || { echo "stray payload: $stray" >&2; return 1; }
  [ ! -e "$T/dist space/cache/DevSDK_OSX109.pkg" ] || { echo "the product fetched DevSDK, which it does not use" >&2; return 1; }
}

test_pkg_only_is_conformant() {
  [ -f "$T/dist space/clt6-2-20261129.1.pkg" ] || return 1
  mkdir -p "$T/repo" && cp "$root/INGREDIENTS.md" "$T/repo/INGREDIENTS.md"
  facts="$(sh "$SHIPYARD_SCRIPTS/artifact-facts.sh" "$T/dist space" 20261129.1 "$T/repo")" || return 1
  printf '%s\n' "$facts" | sh "$SHIPYARD_SCRIPTS/check-artifact-conformance.sh"
}

test_unsigned_pkg_refused() {
  fresh; echo CLTools_Executables_OSX109.pkg > "$T/sigfail"
  rm -rf "$T/dist2"
  ci "$T/bin/user:$T/bin/before" 6.2 --pkg-only "$T/dist2"
  [ "$rc" -eq 1 ] && grep -q "Apple's signature" "$T/err" && [ -z "$(ls "$T/dist2"/*.pkg 2>/dev/null)" ] \
    || { echo "exit $rc, err '$(tail -n 5 "$T/err")'" >&2; return 1; }
}

test_product_install_prints_how_to_use_it() {
  fresh
  ci "" 6.2
  [ "$rc" -eq 0 ] && [ "$(cat "$T/out")" = "/usr/local/mavergreen/clt6-2/CommandLineTools
use it with: DEVELOPER_DIR=/usr/local/mavergreen/clt6-2/CommandLineTools
headers: pass -isysroot /usr/local/mavergreen/sdk10-9/SDKs/MacOSX10.9.sdk, or use --system for /usr/include" ] \
    || { echo "exit $rc, out '$(cat "$T/out")', err '$(tail -n 10 "$T/err")'" >&2; return 1; }
}

test_system_installs_both_in_order() {
  fresh
  ci "$T/bin/before" 6.2 --system
  [ "$rc" -eq 0 ] || { echo "exit $rc, err '$(tail -n 10 "$T/err")'" >&2; return 1; }
  [ "$(sed 's| -target /$||; s|.*/||' "$T/installer.log")" = "CLTools_Executables_OSX109.pkg
DevSDK_OSX109.pkg" ] || { echo "installer log: $(cat "$T/installer.log")" >&2; return 1; }
  grep -q -- '-target /$' "$T/installer.log" \
    && grep -q "not a Mavergreen product" "$T/out" || { echo "out '$(cat "$T/out")'" >&2; return 1; }
  ! grep -q -- '-allowUntrusted' "$T/installer.log" || { echo "trusted an expired certificate early: $(cat "$T/installer.log")" >&2; return 1; }
}

test_system_installs_nothing_when_devsdk_fails() {
  fresh; echo DevSDK_OSX109.pkg > "$T/sigfail"
  ci "$T/bin/before" 6.2 --system
  [ "$rc" -eq 1 ] && [ ! -s "$T/installer.log" ] && grep -q "DevSDK_OSX109.pkg" "$T/err" \
    || { echo "exit $rc, log '$(cat "$T/installer.log")', err '$(tail -n 5 "$T/err")'" >&2; return 1; }
}

test_system_stops_over_an_existing_clt() {
  fresh; printf 'package-id: com.apple.pkg.CLTools_Executables\nversion: 5.1.0.0.1.1396320587\nvolume: /\n' > "$T/existing-clt"
  ci "" 6.2 --system
  [ "$rc" -eq 1 ] && [ ! -s "$T/installer.log" ] && grep -q '5.1.0.0.1.1396320587' "$T/err" && grep -q -- '--reinstall' "$T/err" \
    || { echo "exit $rc, log '$(cat "$T/installer.log")', err '$(cat "$T/err")'" >&2; return 1; }
}

test_system_reinstall_proceeds() {
  fresh; printf 'package-id: com.apple.pkg.CLTools_Executables\nversion: 5.1.0.0.1.1396320587\nvolume: /\n' > "$T/existing-clt"
  ci "" 6.2 --system --reinstall
  [ "$rc" -eq 0 ] && [ "$(wc -l < "$T/installer.log" | tr -d ' ')" -eq 2 ] \
    || { echo "exit $rc, log '$(cat "$T/installer.log")', err '$(tail -n 5 "$T/err")'" >&2; return 1; }
}

test_system_refuses_off_10_9() {
  fresh
  ci "$T/bin/v1015" 6.2 --system
  [ "$rc" -eq 2 ] && [ ! -s "$T/installer.log" ] && grep -q 'OS X 10.9' "$T/err" \
    || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

test_system_with_pkg_only_is_usage() {
  fresh
  ci "" 6.2 --system --pkg-only "$T/dist3"
  [ "$rc" -eq 2 ] && grep -q 'usage: longboat clt' "$T/err" || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

test_reinstall_without_system_is_usage() {
  fresh
  ci "" 6.2 --reinstall
  [ "$rc" -eq 2 ] && grep -q 'usage: longboat clt' "$T/err" || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

# spec: 2026-11-29-longboat-xcode-design final review Important 1 -- a relative --pkg-only DIR works, as an absolute one does
test_pkg_only_takes_a_relative_dir() {
  fresh
  rc=0; : > "$T/installer.log"
  (cd "$T" && PATH="$T/bin/user:$T/bin/stubs:$PATH" sh "$LB" clt install 6.2 --pkg-only "rel dist") >"$T/out" 2>"$T/err" || rc=$?
  [ "$rc" -eq 0 ] && [ -f "$T/rel dist/clt6-2-20261129.1.pkg" ] && [ "$(tail -n 1 "$T/out")" = "$T/rel dist/clt6-2-20261129.1.pkg" ] \
    || { echo "exit $rc, out '$(cat "$T/out")', err '$(tail -n 5 "$T/err")'" >&2; return 1; }
}

# spec: 2026-11-29-longboat-xcode-design final review Minor 5 -- when Apple's installer fails partway, say which pkgs did install and how to finish
test_system_reports_a_partial_install() {
  fresh
  mkdir -p "$T/bin/halfinstaller"
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s/installer.log"\ncase "$*" in *DevSDK*) echo "installer: failed" >&2; exit 1 ;; esac\n' "$T" > "$T/bin/halfinstaller/installer"
  chmod 755 "$T/bin/halfinstaller/installer"
  ci "$T/bin/halfinstaller" 6.2 --system
  [ "$rc" -eq 1 ] && grep -q 'CLTools_Executables_OSX109.pkg is installed' "$T/err" && grep -q -- '--reinstall' "$T/err" \
    || { echo "exit $rc, err '$(tail -n 5 "$T/err")'" >&2; return 1; }
}

# spec: 2026-11-29-longboat-xcode-design final review Minor 8 -- --system needs room for every pkg it fetches, not only the first
test_system_space_counts_every_pkg() {
  fresh
  mkdir -p "$T/bin/tightdisk"
  printf '#!/bin/sh\necho "Filesystem 1024-blocks Used Available Capacity Mounted on"\necho "/dev/disk0s2 1000 400 600 40%% /"\n' > "$T/bin/tightdisk/df"
  chmod 755 "$T/bin/tightdisk/df"
  ci "$T/bin/tightdisk" 6.2 --system
  [ "$rc" -eq 1 ] && grep -q 'GB free in' "$T/err" && [ ! -s "$T/installer.log" ] \
    || { echo "exit $rc, err '$(tail -n 5 "$T/err")'" >&2; return 1; }
}

# spec: src/devtools.sh lb_dt_signatures -- on and after 2029-04-14, when the certificate that signs Apple's CLT pkgs
#       expires, the signature check is skipped with a note and the sha256 pins alone decide
test_signature_after_expiry() {
  fresh; echo CLTools_Executables_OSX109.pkg > "$T/sigfail"
  rm -rf "$T/dist4"
  ci "$T/bin/user:$T/bin/after" 6.2 --pkg-only "$T/dist4"
  [ "$rc" -eq 0 ] && [ -f "$T/dist4/clt6-2-20261129.1.pkg" ] || { said; return 1; }
  one_expiry_note
}

test_system_signature_after_expiry() {
  fresh; echo DevSDK_OSX109.pkg > "$T/sigfail"
  ci "$T/bin/after" 6.2 --system
  [ "$rc" -eq 0 ] && [ "$(wc -l < "$T/installer.log" | tr -d ' ')" -eq 2 ] || { said; return 1; }
  # platform: Apple's installer (man installer) refuses a pkg whose certificate has expired unless -allowUntrusted
  [ "$(grep -c -- '^-allowUntrusted -pkg ' "$T/installer.log")" -eq 2 ] || { echo "installer: $(cat "$T/installer.log")" >&2; return 1; }
  one_expiry_note
}

test_system_needs_root() {
  fresh
  ci "$T/bin/user" 6.2 --system
  [ "$rc" -eq 2 ] && grep -q 'sudo longboat clt install 6.2 --system' "$T/err" || { echo "exit $rc, err '$(cat "$T/err")'" >&2; return 1; }
}

for t in test_pkg_only_builds_clt_pkg test_pkg_only_is_conformant test_unsigned_pkg_refused \
  test_product_install_prints_how_to_use_it test_system_installs_both_in_order \
  test_system_installs_nothing_when_devsdk_fails test_system_stops_over_an_existing_clt test_system_reinstall_proceeds \
  test_system_refuses_off_10_9 test_system_with_pkg_only_is_usage test_reinstall_without_system_is_usage \
  test_system_needs_root test_pkg_only_takes_a_relative_dir test_system_reports_a_partial_install \
  test_system_space_counts_every_pkg test_signature_after_expiry test_system_signature_after_expiry; do
  check "$t"
done
exit "$fail"
