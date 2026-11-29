#!/bin/sh
# platform: host-agnostic
#   usage: . devtools.sh     (sourced; needs LIBEXEC and LONGBOAT_SHIPYARD_DIR; uninstall also needs uninstall.sh)
#          <kind> is xcode or clt: Apple's Xcode, or Apple's Command Line Tools, that run on Mavericks
#          lb_dt_pins <kind>            the pin file: LONGBOAT_PINS_DIR/<kind>.tsv, else the shipped
#                                       LIBEXEC/pins/<kind>.tsv, else the checkout's <kind>/pins.tsv
#          lb_dt_offered <kind>         one line per offered version, from its first pin row:
#                                       <version> <short> <url> <sha256> <bytes> <expanded_bytes> <min_os>;
#                                       non-zero when the copied registry cannot answer
#          lb_dt_lookup <kind> <ver>    the one matching line; return 1 when none matches, 3 when lb_dt_offered fails
#          lb_dt_files <kind> <ver>     every pin row of <ver>, in file order, as <url> <sha256>
#          lb_dt_list <kind>            <version> <short> installed|available, one per offered version
#          lb_dt_fetch <kind> <ver> <dir>  fetch and verify every file of <ver> into <dir>, printing each path
#          lb_dt_space <expanded_bytes> <dir>...  0 when every <dir> has 3 times <expanded_bytes> free
#          lb_dt_min_os <what> <min_os> 0 when this Mac's OS X is <min_os> or later
#          lb_dt_uninstall <kind> <ver> runs the installed mavergreen helper's uninstall for <ver>'s product
# spec: tests/devtools-test.sh -- Longboat owns these pins, as it owns installmedia's, since no family build
#       uses an Xcode; a version is offered only when the copied registry has its short name.

lb_dt_pins() {
  if [ -n "${LONGBOAT_PINS_DIR:-}" ]; then
    printf '%s/%s.tsv\n' "$LONGBOAT_PINS_DIR" "$1"
  elif [ -f "$LIBEXEC/pins/$1.tsv" ]; then
    printf '%s/pins/%s.tsv\n' "$LIBEXEC" "$1"
  else
    printf '%s/../%s/pins.tsv\n' "$LIBEXEC" "$1"
  fi
}

# spec: tests/devtools-test.sh test_fetch_unknown_version -- "Xcode 6.2", "the Command Line Tools 6.2"
lb_dt_what() {
  case "$1" in
    xcode) printf 'Xcode %s\n' "$2" ;;
    clt) printf 'the Command Line Tools %s\n' "$2" ;;
  esac
}

lb_dt_is() { case "$1" in clt) echo are ;; *) echo is ;; esac; }

# spec: tests/devtools-test.sh test_xcode_list_offers_registered_only, test_list_fails_when_the_registry_cannot_answer
lb_dt_offered() {
  _lb_pf="$(lb_dt_pins "$1")"
  [ -f "$_lb_pf" ] || { echo "longboat: no $1 pins at $_lb_pf" >&2; return 1; }
  awk -F '\t' '!/^#/ && NF && !($1 in seen) {
      seen[$1] = 1
      if (NF == 8) print $1, $2, $4, $5, $6, $7, $8; else print $1, $2, $3, $4, $5, $6, $7
    }' "$_lb_pf" | while read -r _lb_v _lb_s _lb_rest; do
    _lb_rc=0
    sh "$LONGBOAT_SHIPYARD_DIR/product-name.sh" identifier "$_lb_s" >/dev/null 2>&1 || _lb_rc=$?
    case "$_lb_rc" in
      0) echo "$_lb_v $_lb_s $_lb_rest" ;;
      1) ;;
      *) echo "longboat: the shipyard scripts in $LONGBOAT_SHIPYARD_DIR cannot say whether $_lb_s is registered" >&2
         exit 1 ;;
    esac
  done
}

lb_dt_lookup() {
  _lb_all="$(lb_dt_offered "$1")" || return 3
  _lb_hit="$(printf '%s\n' "$_lb_all" | awk -v v="$2" '$1 == v')"
  [ -n "$_lb_hit" ] || return 1
  printf '%s\n' "$_lb_hit"
}

lb_dt_versions() {
  lb_dt_offered "$1" | awk 'NF { printf "%s%s", sep, $1; sep = " " } END { print "" }'
}

lb_dt_files() {
  awk -F '\t' -v v="$2" '!/^#/ && $1 == v { if (NF == 8) print $4, $5; else print $3, $4 }' "$(lb_dt_pins "$1")"
}

lb_dt_list() {
  _lb_all="$(lb_dt_offered "$1")" || return 1
  [ -n "$_lb_all" ] || return 0
  printf '%s\n' "$_lb_all" | while read -r _lb_v _lb_s _lb_rest; do
    if [ -f "${LONGBOAT_ROOT:-}/usr/local/mavergreen/$_lb_s/mavergreen.plist" ]; then
      echo "$_lb_v $_lb_s installed"
    else
      echo "$_lb_v $_lb_s available"
    fi
  done
}

# spec: tests/devtools-test.sh lb_dt_need <kind> <ver> -- the lookup every verb starts with: exit 2 naming
#       what is offered when <ver> is not, 1 when the pins or registry cannot answer
lb_dt_need() {
  _lb_line="$(lb_dt_lookup "$1" "$2")" || {
    [ $? -eq 1 ] || return 1
    echo "longboat: no $(lb_dt_what "$1" "" | sed 's/ *$//; s/^the //') for version '$2'; offered: $(lb_dt_versions "$1")" >&2
    return 2
  }
  printf '%s\n' "$_lb_line"
}

# spec: tests/devtools-test.sh test_fetch_prints_the_verified_path, test_fetch_rejects_a_bad_cached_file --
#       shipyard's verified fetch: a cached file is checked again, and one that fails is deleted
lb_dt_fetch() {
  lb_dt_need "$1" "$2" >/dev/null || return
  (
    . "$LONGBOAT_SHIPYARD_DIR/mavericks_fetch.sh"
    lb_dt_files "$1" "$2" | while read -r _lb_url _lb_sha; do
      _lb_name="${_lb_url##*/}"
      shipyard_fetch_verified "$_lb_url" "$_lb_sha" "$3" "$_lb_name" >&2 || exit 1
      printf '%s/%s\n' "$3" "$_lb_name"
    done
  )
}

lb_dt_fetch_cli() {
  _lb_k="$1"
  shift
  [ $# -eq 3 ] && [ "$2" = --into ] && [ -n "$3" ] || {
    echo "usage: longboat $_lb_k fetch <version> --into DIR" >&2
    return 2
  }
  lb_dt_fetch "$_lb_k" "$1" "$3"
}

# spec: tests/devtools-test.sh test_space_refuses_with_the_number -- the .dmg, the unpacked tree and the pkg
#       staging can all exist at once, so it asks for 3 times the expanded size, in decimal GB
lb_dt_space() {
  _lb_exp="$1"
  shift
  for _lb_d in "$@"; do
    _lb_probe="$_lb_d"
    while [ ! -d "$_lb_probe" ]; do _lb_probe="$(dirname "$_lb_probe")"; done
    _lb_avail="$(df -Pk "$_lb_probe" | tail -n 1 | awk '{ print $4 }')"
    _lb_msg="$(awk -v e="$_lb_exp" -v a="$_lb_avail" 'BEGIN {
        need = 3 * e; have = a * 1024
        if (have >= need) exit 0
        g = need / 1e9; ng = (g == int(g)) ? g : int(g) + 1
        printf "%d %d\n", ng, int(have / 1e9); exit 1 }')" && continue
    set -- $_lb_msg
    echo "longboat: needs $1 GB free in $_lb_d, has $2 GB" >&2
    return 1
  done
}

lb_dt_min_os() {
  _lb_os="$(sw_vers -productVersion)" || return 1
  [ "$(. "$LONGBOAT_SHIPYARD_DIR/lib/vercmp.sh"; ver_cmp "$_lb_os" "$2")" -ge 0 ] && return 0
  echo "longboat: $1 needs OS X $2 or later; this Mac has $_lb_os" >&2
  return 1
}

lb_dt_uninstall() {
  [ $# -eq 2 ] && [ -n "$2" ] || { echo "usage: longboat $1 uninstall <version>" >&2; return 2; }
  _lb_line="$(lb_dt_need "$1" "$2")" || return
  set -- "$1" "$2" $_lb_line
  [ "$(id -u)" -eq 0 ] || {
    echo "longboat: removing $(lb_dt_what "$1" "$2") needs root: sudo longboat $1 uninstall $2" >&2
    return 2
  }
  [ -f "${LONGBOAT_ROOT:-}/usr/local/mavergreen/$4/mavergreen.plist" ] || {
    echo "longboat: $(lb_dt_what "$1" "$2") $(lb_dt_is "$1") not installed" >&2
    return 1
  }
  _lb_deps="$(lb_sdk_dependents "$4")" || return 1
  if [ -n "$_lb_deps" ]; then
    {
      echo "longboat: $(lb_dt_what "$1" "$2") $(lb_dt_is "$1") in use: these products link into $4, so remove them first:"
      printf '%s\n' "$_lb_deps" | sed 's/^/  sudo mavergreen uninstall /'
    } >&2
    return 1
  fi
  _lb_helper="${LONGBOAT_ROOT:-}/usr/local/bin/mavergreen"
  [ -x "$_lb_helper" ] || {
    echo "longboat: no mavergreen helper at $_lb_helper; reinstall Longboat's pkg, which carries it" >&2
    return 1
  }
  exec "$_lb_helper" uninstall "$4"
}
