#!/bin/sh
# platform: host-agnostic
# spec: tests/webkit-fetch-test.sh, tests/webkit-install-test.sh -- the fixture set both share, sourced after set -eu
#       and $root: two pkgs built here and served from file://, with the pins, recipe, manifest and stubs (pkgutil,
#       date, df, id, uname) a fetch or install of it needs. Sets LB, T, TMPDIR, the LONGBOAT_* environment,
#       $SHORT, $FW, $WC and $tab, and traps T's removal.
LB="$root/src/longboat"
: "${SHIPYARD_SCRIPTS:=/usr/local/mavergreen/shipyard/share/cmake/MavericksShipyard/scripts}"
LONGBOAT_SHIPYARD_DIR="${LONGBOAT_SHIPYARD_DIR:-$SHIPYARD_SCRIPTS}"
export LONGBOAT_SHIPYARD_DIR

T=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/longboat-wkfix.XXXXXX")" && pwd)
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
