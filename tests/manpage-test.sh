#!/bin/sh
# platform: host-agnostic
# spec: docs/longboat.1 -- the manual page is the full reference: it names every command longboat --help
#       names, has the reference's sections, and is clean mdoc wherever mandoc can say so
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
PAGE="$root/docs/longboat.1"
T=$(mktemp -d "${TMPDIR:-/tmp}/longboat-manpage.XXXXXX")
trap 'rm -rf "$T"' EXIT
fail=0

check() {
  if "$@"; then echo "ok: $1"; else echo "FAIL: $1" >&2; fail=1; fi
}

# platform: 10.9 has groff's nroff and no mandoc; modern macOS and most Linux have mandoc or groff. col -b drops
#           the overstrikes both use for bold and underline, and tr folds the page's line breaks away. groff 1.23
#           writes SGR escapes instead of overstrikes unless GROFF_NO_SGR is set; 10.9's groff ignores it
render() {
  if command -v mandoc >/dev/null 2>&1; then
    mandoc -Tascii "$PAGE"
  else
    GROFF_NO_SGR=1 nroff -Tascii -mdoc -rLL=250n "$PAGE"
  fi | col -b | tr -s ' \t\n' '   '
}

test_page_exists() {
  [ -f "$PAGE" ] || { echo "no $PAGE" >&2; return 1; }
}

test_names_every_help_command() {
  render > "$T/page" || return 1
  sh "$root/src/longboat" --help | sed -n 's/^[[:space:]]*\(usage: \)\{0,1\}\(longboat [a-z-].*\)$/\2/p' \
    | tr -d '<>' | tr -s ' ' > "$T/commands"
  [ -s "$T/commands" ] || { echo "longboat --help names no commands" >&2; return 1; }
  while IFS= read -r c; do
    grep -qF -- "$c" "$T/page" || { echo "the manual page does not name: $c" >&2; return 1; }
  done < "$T/commands"
}

# spec: .superpowers/specs/2026-11-29-longboat-xcode-design.md -- shipyard's condition for clt install --system:
#       the page says plainly that it is not a Mavergreen product and that mavergreen uninstall does not know it
test_clt_system_disclaims() {
  render > "$T/page" || return 1
  # spec: release-notes/20261129.3 -- a build that patches its SDK must fetch one: an installed SDK is root's
  grep -q 'patches the SDK' "$T/page" || { echo "the page does not tell a build that patches the SDK to fetch it" >&2; return 1; }
  # spec: 2026-11-29-longboat-xcode-design final review Minor 6 -- where --pkg-only's downloads go
  grep -q 'DIR/cache' "$T/page" || { echo "the page does not say --pkg-only downloads go to DIR/cache" >&2; return 1; }
  grep -q 'not a Mavergreen product' "$T/page" && grep -q 'mavergreen uninstall does not know' "$T/page" \
    || { echo "the page does not disclaim clt install --system" >&2; return 1; }
}

# spec: src/devtools.sh lb_dt_signatures -- the page says clt install's signature check also stops on 2029-04-14,
#       and that --system then hands Apple's installer -allowUntrusted
test_clt_signature_expiry() {
  render > "$T/page" || return 1
  grep -q 'Command Line Tools packages expires on 2029-04-14' "$T/page" && grep -qF -- '-allowUntrusted' "$T/page" \
    || { echo "the page does not say what happens to clt install's signature check on 2029-04-14" >&2; return 1; }
}

# spec: docs/longboat.1 -- the page says where each period WebKit set comes from, what checks it, where it
#       installs, the verbs and flags, and that Apple's signatures stop counting on 2029-04-14
test_documents_webkit() {
  render > "$T/page" || return 1
  for w in 'webkit list' 'webkit install' 'webkit uninstall' 'webkit fetch' '--into' '--pkg-only' \
      /usr/local/mavergreen/webkit9537-78-2 /usr/local/mavergreen/webkit6534-59-10 \
      'webkit9537-78-2 for 10.9' 'webkit6534-59-10 for 10.6' 'Safari 9.1.3' 'Safari 5.1.10' '10.9.5 combo' \
      '10.6.8 combo' 'BaseSystem' 'DevSDK' '2029-04-14' 'pkgutil' 'manifest' '9 files and 2 directories' 'bsdtar' '7zz'; do
    grep -qF -- "$w" "$T/page" || { echo "the manual page does not say: $w" >&2; return 1; }
  done
}

test_has_the_reference_sections() {
  render > "$T/page" || return 1
  for s in NAME SYNOPSIS DESCRIPTION COMMANDS "MEDIA SOURCES" "EXIT STATUS" FILES ENVIRONMENT COMPATIBILITY "SEE ALSO"; do
    grep -qF " $s " "$T/page" || { echo "the manual page has no $s section" >&2; return 1; }
  done
}

test_names_the_paths_and_old_forms() {
  render > "$T/page" || return 1
  for w in /usr/local/mavergreen/sdk10-9/SDKs/MacOSX10.9.sdk /usr/local/mavergreen/var/longboat \
      "longboat install" "longboat fetch installer" "longboat verify installer" "--auth-header-env"; do
    grep -qF -- "$w" "$T/page" || { echo "the manual page does not name $w" >&2; return 1; }
  done
}

test_lints_clean() {
  command -v mandoc >/dev/null 2>&1 || { echo "skip: no mandoc" >&2; return 0; }
  out="$(mandoc -Tlint -Wwarning "$PAGE" 2>&1)" || true
  [ -z "$out" ] || { printf '%s\n' "$out" >&2; return 1; }
}

# spec: docs/longboat.1 SEE ALSO -- every .Xr names a page a reader's system has; mavergreen and packer have
#       none, so the page names them as commands instead
test_cross_references_exist() {
  sed -n 's/^\.Xr \([^ ]*\) .*/\1/p' "$PAGE" | sort -u > "$T/xr"
  printf '%s\n' clang curl shasum xz > "$T/known"
  comm -23 "$T/xr" "$T/known" > "$T/unknown"
  [ ! -s "$T/unknown" ] || { echo "the manual page cross-references pages that may not exist: $(cat "$T/unknown")" >&2; return 1; }
}

# spec: docs/longboat.1 COMPATIBILITY -- the old spellings are named there and nowhere else a reader looks
test_docs_use_the_new_forms() {
  for d in README.md INGREDIENTS.md docs/DEVELOPING.md; do
    if grep -nE 'longboat (install|fetch installer|verify installer|fetch [0-9])' "$root/$d" >&2; then
      echo "^ $d names an old form" >&2
      return 1
    fi
  done
}

for t in test_page_exists test_names_every_help_command test_clt_system_disclaims test_clt_signature_expiry test_documents_webkit test_has_the_reference_sections \
    test_names_the_paths_and_old_forms test_lints_clean test_cross_references_exist test_docs_use_the_new_forms; do
  check "$t"
done
exit "$fail"
