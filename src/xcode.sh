#!/bin/sh
# platform: macOS-only -- hdiutil mounts the .dmg, ditto copies Xcode.app, codesign checks Apple's signature, and
#           the copied shipyard scripts build the pkg that installer installs
#   usage: . xcode.sh     (sourced; needs devtools.sh, install.sh, progress.sh and LONGBOAT_SHIPYARD_DIR)
#          lb_xcode_install <version> [--pkg-only DIR]
# spec: tests/xcode-install-test.sh -- an Xcode installs as its own Mavergreen product,
#       /usr/local/mavergreen/<short>/Xcode.app, never in /Applications; nothing is packaged until Apple's
#       signature on the copied Xcode.app checks out. Longboat never runs xcode-select and never accepts
#       Apple's licence for anyone.

# spec: tests/xcode-install-test.sh test_codesign_is_asked_for_apple -- 10.9's codesign has no --strict
lb_xcode_signature() {
  codesign --verify --deep -R='anchor apple' "$1" || {
    echo "longboat: $1 does not carry Apple's signature (codesign --verify --deep -R='anchor apple'); nothing was installed" >&2
    return 1
  }
}

# spec: lb_xcode_copy <dmg> <work> <dest>: mount <dmg> read-only at <work>/mnt, copy its Xcode.app to <dest>,
#       and detach; the caller's trap detaches it if this is interrupted
lb_xcode_copy() {
  mkdir -p "$2/mnt" "$(dirname "$3")" || return 1
  hdiutil attach -quiet -readonly -nobrowse -noverify -noautoopen -mountpoint "$2/mnt" "$1" || return 1
  _lb_xrc=0
  if [ -d "$2/mnt/Xcode.app" ]; then
    ditto --norsrc --noextattr --noacl "$2/mnt/Xcode.app" "$3" && lb_dt_unlink "$3" || _lb_xrc=1
  else
    echo "longboat: $1 holds no Xcode.app" >&2
    _lb_xrc=1
  fi
  hdiutil detach -quiet "$2/mnt" || hdiutil detach -quiet -force "$2/mnt" || _lb_xrc=1
  return "$_lb_xrc"
}

lb_xcode_cleanup() {
  [ -n "${_lb_xw:-}" ] || return 0
  if [ -d "$_lb_xw/mnt" ] && hdiutil info | grep -qF "$_lb_xw/mnt"; then
    hdiutil detach -quiet -force "$_lb_xw/mnt" 2>/dev/null || true
  fi
  rm -rf "$_lb_xw"
}

lb_xcode_install() {
  _lb_ver="" _lb_pkgonly=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --pkg-only) [ $# -ge 2 ] && [ -n "$2" ] || { xcode_usage >&2; return 2; }
        _lb_pkgonly="$2"; shift 2 ;;
      -*) xcode_usage >&2; return 2 ;;
      *) [ -z "$_lb_ver" ] || { xcode_usage >&2; return 2; }
        _lb_ver="$1"; shift ;;
    esac
  done
  [ -n "$_lb_ver" ] || { xcode_usage >&2; return 2; }
  _lb_line="$(lb_dt_need xcode "$_lb_ver")" || return
  set -- $_lb_line
  _lb_short="$2" _lb_exp="$6" _lb_min="$7"
  lb_dt_prepare xcode "$_lb_ver" "$_lb_short" "$_lb_pkgonly" || return
  lb_dt_min_os "Xcode $_lb_ver" "$_lb_min" || return 1
  if [ -n "$_lb_pkgonly" ]; then lb_progress_init 6; else lb_progress_init 7; fi
  lb_step_run 1 "checking free space" lb_dt_space "$_lb_exp" "$_lb_cache" "${TMPDIR:-/tmp}" || return 1
  _lb_dmg="$(lb_step_show 2 "fetching Xcode $_lb_ver" lb_dt_fetch xcode "$_lb_ver" "$_lb_cache")" || return 1
  _lb_xw="$(lb_dt_workdir xcode)" || return 1
  trap 'lb_xcode_cleanup' EXIT
  trap 'exit 1' HUP INT TERM
  _lb_rc=0
  lb_xcode_build "$_lb_dmg" || _lb_rc=$?
  lb_xcode_cleanup
  trap - EXIT HUP INT TERM
  [ "$_lb_rc" -eq 0 ] || return "$_lb_rc"
  [ -z "$_lb_pkgonly" ] || return 0
  printf '/usr/local/mavergreen/%s/Xcode.app\n' "$_lb_short"
  printf 'use it with: DEVELOPER_DIR=/usr/local/mavergreen/%s/Xcode.app/Contents/Developer\n' "$_lb_short"
  # spec: 2026-11-29-longboat-xcode-design final review Important 2 -- sudo drops DEVELOPER_DIR, so the hint names this Xcode's own xcodebuild
  printf 'its first use may ask you to run: sudo /usr/local/mavergreen/%s/Xcode.app/Contents/Developer/usr/bin/xcodebuild -license\n' "$_lb_short"
}

lb_xcode_build() {
  _lb_app="$_lb_xw/root/usr/local/mavergreen/$_lb_short/Xcode.app"
  lb_step_run 3 "copying Xcode.app out of the image" lb_xcode_copy "$1" "$_lb_xw" "$_lb_app" || return 1
  lb_step_run 4 "checking Apple's signature" lb_xcode_signature "$_lb_app" || return 1
  lb_step_run 5 "building the Xcode pkg" lb_dt_pkg "$_lb_xw" "$_lb_short" "Xcode $_lb_ver" "$_lb_id" "$_lb_lbver" \
    "usr/local/mavergreen/$_lb_short/Xcode.app/Contents/Developer/Platforms" || return 1
  lb_step_run 6 "adding the install floor" lb_dt_floor "$_lb_xw" "$_lb_short" "Xcode $_lb_ver (installed by Longboat)" \
    "$_lb_id" "$_lb_lbver" "$_lb_base" || return 1
  lb_dt_deliver 7 "$_lb_xw" "$_lb_short" "$_lb_lbver" "$_lb_pkgonly"
}
