#!/bin/sh
# platform: macOS-only -- pkgutil checks Apple's signature, xar and cpio unpack Apple's pkg, the copied shipyard
#           scripts build the product pkg, and installer installs either
#   usage: . clt.sh     (sourced; needs devtools.sh, install.sh, progress.sh and LONGBOAT_SHIPYARD_DIR)
#          lb_clt_install <version> [--pkg-only DIR] [--system [--reinstall]]
# spec: tests/clt-install-test.sh -- as a product, Apple's CommandLineTools tree from the CLTools_Executables pkg
#       installs under /usr/local/mavergreen/<short>/, and nothing outside it: headers come from an SDK. With
#       --system, Apple's own pkgs, unmodified, go to Apple's installer, which puts them in
#       /Library/Developer/CommandLineTools and /usr/include with Apple's receipts. That is not a Mavergreen
#       product, and Longboat never changes or removes it afterwards.

# spec: tests/clt-install-test.sh test_unsigned_pkg_refused -- pkgutil must say "signed Apple Software", until the
#       certificate's expiry (src/devtools.sh lb_dt_signatures)
lb_clt_signature() {
  for _lb_p in "$@"; do
    pkgutil --check-signature "$_lb_p" 2>/dev/null | grep -q 'Status: signed Apple Software' || {
      echo "longboat: $_lb_p does not carry Apple's signature (pkgutil --check-signature); nothing was installed" >&2
      return 1
    }
  done
}

# spec: lb_clt_unpack <pkg> <work> <dest>: Apple's Payload, unpacked in <work>/payload, whose
#       Library/Developer/CommandLineTools becomes <dest>; Apple's Scripts are neither run nor kept
lb_clt_unpack() {
  mkdir -p "$2/x" "$2/payload" "$(dirname "$3")" || return 1
  (cd "$2/x" && xar -xf "$1" Payload) || return 1
  if gzip -t "$2/x/Payload" 2>/dev/null; then
    (cd "$2/payload" && gzip -dc "$2/x/Payload" | cpio -idm 2>/dev/null) || return 1
  else
    (cd "$2/payload" && cpio -idm < "$2/x/Payload" 2>/dev/null) || return 1
  fi
  rm -rf "$2/x"
  [ -d "$2/payload/Library/Developer/CommandLineTools" ] || {
    echo "longboat: $1 holds no Library/Developer/CommandLineTools" >&2
    return 1
  }
  mv "$2/payload/Library/Developer/CommandLineTools" "$3" && rm -rf "$2/payload" && lb_dt_unlink "$3"
}

lb_clt_cleanup() { [ -z "${_lb_cw:-}" ] || rm -rf "$_lb_cw"; }

lb_clt_install() {
  _lb_ver="" _lb_pkgonly="" _lb_system="" _lb_reinstall=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --pkg-only) [ $# -ge 2 ] && [ -n "$2" ] || { clt_usage >&2; return 2; }
        _lb_pkgonly="$2"; shift 2 ;;
      --system) _lb_system=1; shift ;;
      --reinstall) _lb_reinstall=1; shift ;;
      -*) clt_usage >&2; return 2 ;;
      *) [ -z "$_lb_ver" ] || { clt_usage >&2; return 2; }
        _lb_ver="$1"; shift ;;
    esac
  done
  [ -n "$_lb_ver" ] || { clt_usage >&2; return 2; }
  if [ -n "$_lb_system" ]; then
    [ -z "$_lb_pkgonly" ] || { clt_usage >&2; return 2; }
  else
    [ -z "$_lb_reinstall" ] || { clt_usage >&2; return 2; }
  fi
  _lb_line="$(lb_dt_need clt "$_lb_ver")" || return
  set -- $_lb_line
  _lb_short="$2" _lb_exp="$6" _lb_min="$7"
  if [ -n "$_lb_system" ]; then
    lb_clt_system
    return
  fi
  lb_dt_prepare clt "$_lb_ver" "$_lb_short" "$_lb_pkgonly" || return
  lb_dt_min_os "the Command Line Tools $_lb_ver" "$_lb_min" || return 1
  if [ -n "$_lb_pkgonly" ]; then lb_progress_init 6; else lb_progress_init 7; fi
  lb_step_run 1 "checking free space" lb_dt_space "$_lb_exp" "$_lb_cache" "${TMPDIR:-/tmp}" || return 1
  _lb_pkg="$(lb_step_show 2 "fetching the Command Line Tools $_lb_ver" lb_dt_fetch clt "$_lb_ver" "$_lb_cache" first)" || return 1
  lb_dt_signatures 3 "checking Apple's signature" lb_clt_signature "$_lb_pkg" || return 1
  _lb_cw="$(lb_dt_workdir clt)" || return 1
  trap 'lb_clt_cleanup' EXIT
  trap 'exit 1' HUP INT TERM
  _lb_rc=0
  lb_clt_build "$_lb_pkg" || _lb_rc=$?
  lb_clt_cleanup
  trap - EXIT HUP INT TERM
  [ "$_lb_rc" -eq 0 ] || return "$_lb_rc"
  [ -z "$_lb_pkgonly" ] || return 0
  printf '/usr/local/mavergreen/%s/CommandLineTools\n' "$_lb_short"
  printf 'use it with: DEVELOPER_DIR=/usr/local/mavergreen/%s/CommandLineTools\n' "$_lb_short"
  echo "headers: pass -isysroot /usr/local/mavergreen/sdk10-9/SDKs/MacOSX10.9.sdk, or use --system for /usr/include"
}

lb_clt_build() {
  lb_step_run 4 "unpacking Apple's pkg" lb_clt_unpack "$1" "$_lb_cw" \
    "$_lb_cw/root/usr/local/mavergreen/$_lb_short/CommandLineTools" || return 1
  lb_step_run 5 "building the Command Line Tools pkg" lb_dt_pkg "$_lb_cw" "$_lb_short" \
    "Command Line Tools $_lb_ver" "$_lb_id" "$_lb_lbver" || return 1
  lb_step_run 6 "adding the install floor" lb_dt_floor "$_lb_cw" "$_lb_short" \
    "Command Line Tools $_lb_ver (installed by Longboat)" "$_lb_id" "$_lb_lbver" "$_lb_base" || return 1
  lb_dt_deliver 7 "$_lb_cw" "$_lb_short" "$_lb_lbver" "$_lb_pkgonly"
}

# spec: tests/clt-install-test.sh test_system_* -- Apple's product is for OS X 10.9 alone; every pkg passes its
#       pin and Apple's signature before the first runs; an installed Command Line Tools is never replaced
#       unless the user says --reinstall
lb_clt_system() {
  [ "$(id -u)" -eq 0 ] || {
    echo "longboat: installing Apple's Command Line Tools needs root: sudo longboat clt install $_lb_ver --system" >&2
    return 2
  }
  _lb_os="$(sw_vers -productVersion)" || return 1
  case "$_lb_os" in
    10.9|10.9.*) ;;
    *) echo "longboat: Apple's Command Line Tools $_lb_ver for OS X 10.9 install only on OS X 10.9; this Mac has $_lb_os" >&2
       return 2 ;;
  esac
  if _lb_have="$(pkgutil --pkg-info com.apple.pkg.CLTools_Executables 2>/dev/null)" && [ -z "$_lb_reinstall" ]; then
    _lb_hv="$(printf '%s\n' "$_lb_have" | sed -n 's/^version: //p')"
    echo "longboat: Command Line Tools ${_lb_hv:-of an unknown version} are already installed; --reinstall installs Apple's $_lb_ver over them" >&2
    return 1
  fi
  _lb_cache="${LONGBOAT_ROOT:-}/usr/local/mavergreen/var/longboat"
  _lb_n="$(lb_dt_files clt "$_lb_ver" | wc -l | tr -d ' ')"
  # spec: tests/clt-install-test.sh test_system_space_counts_every_pkg -- room for every pkg, in the cache and on /
  _lb_all="$(awk -F '\t' -v v="$_lb_ver" '!/^#/ && $1 == v { s += $7 } END { printf "%.0f\n", s }' "$(lb_dt_pins clt)")"
  lb_progress_init "$((3 + _lb_n))"
  lb_step_run 1 "checking free space" lb_dt_space "$_lb_all" "$_lb_cache" / || return 1
  _lb_pkgs="$(lb_step_show 2 "fetching Apple's Command Line Tools $_lb_ver" lb_dt_fetch clt "$_lb_ver" "$_lb_cache")" || return 1
  _lb_oifs="$IFS"
  IFS='
'
  set -- $_lb_pkgs
  IFS="$_lb_oifs"
  lb_dt_signatures 3 "checking Apple's signatures" lb_clt_signature "$@" || return 1
  # spec: tests/clt-install-test.sh test_system_signature_after_expiry -- once the certificate has expired, Apple's
  #       installer takes the pkgs, already checked against their pins, only with -allowUntrusted
  _lb_trust=""
  if lb_dt_expired; then _lb_trust=-allowUntrusted; fi
  _lb_i=3 _lb_done=""
  for _lb_p in "$@"; do
    _lb_i=$((_lb_i + 1))
    lb_step_start "$_lb_i" "installing ${_lb_p##*/}"
    _lb_irc=0
    installer $_lb_trust -pkg "$_lb_p" -target / >&2 || _lb_irc=1
    lb_step_end "$_lb_i" "installing ${_lb_p##*/}" "$_lb_irc"
    # spec: tests/clt-install-test.sh test_system_reports_a_partial_install
    if [ "$_lb_irc" -ne 0 ]; then
      for _lb_d in $_lb_done; do echo "longboat: $_lb_d is installed" >&2; done
      [ -z "$_lb_done" ] || echo "longboat: Apple's installer failed on ${_lb_p##*/}; to finish, run: sudo longboat clt install $_lb_ver --system --reinstall" >&2
      return 1
    fi
    _lb_done="$_lb_done ${_lb_p##*/}"
  done
  echo "Apple's Command Line Tools $_lb_ver are installed in /Library/Developer/CommandLineTools and /usr/include; they are not a Mavergreen product"
}
