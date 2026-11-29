#!/bin/sh
# platform: host-agnostic
#   usage: . webkit.sh     (sourced; needs devtools.sh and LIBEXEC)
#          lb_wk_resolve <os-or-version>  prints the set's version; exit 2 naming the offered sets when none
#                                         matches, 1 when lb_dt_offered cannot answer
#          lb_wk_dir <short>              prints the set's recipe dir
# spec: tests/webkit-test.sh -- WebKit is the third devtools kind: a period WebKit set, assembled from Apple's own
#       packages, offered by Longboat's own pins (webkit/pins.tsv) when the copied registry has its short name,
#       and named by its OS (10.9) or its version (9537.78.2) alike.

# spec: tests/webkit-test.sh test_os_resolves_to_its_set, test_unknown_os_lists_the_offered -- the pin file's
#       version and OS fields name the same set, and each OS has exactly one
lb_wk_resolve() {
  _lb_all="$(lb_dt_offered webkit)" || return 1
  _lb_hit="$(printf '%s\n' "$_lb_all" | awk -v a="$1" 'NF && ($1 == a || $7 == a) { print $1; exit }')"
  if [ -z "$_lb_hit" ]; then
    _lb_offered="$(printf '%s\n' "$_lb_all" | awk 'NF { printf "%s%s (%s)", sep, $1, $7; sep = ", " }')"
    echo "longboat: no WebKit for OS or version '$1'; offered: $_lb_offered" >&2
    return 2
  fi
  printf '%s\n' "$_lb_hit"
}

# spec: tests/webkit-test.sh test_dir_prefers_the_override_then_libexec_then_the_checkout -- as lb_dt_pins finds
#       a pin file: the override, the shipped copy, then the checkout
lb_wk_dir() {
  if [ -n "${LONGBOAT_WEBKIT_DIR:-}" ]; then
    printf '%s/%s\n' "$LONGBOAT_WEBKIT_DIR" "$1"
  elif [ -d "$LIBEXEC/webkit/$1" ]; then
    printf '%s/webkit/%s\n' "$LIBEXEC" "$1"
  else
    printf '%s/../webkit/%s\n' "$LIBEXEC" "$1"
  fi
}
