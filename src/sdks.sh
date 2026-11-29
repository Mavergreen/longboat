#!/bin/sh
# platform: host-agnostic
#   usage: . sdks.sh     (sourced; needs LONGBOAT_SHIPYARD_DIR)
#          lb_offered           one line per offered SDK: <version> <short> <arch> <sdkdir>, where <arch> is the
#                               arch whose build target it is, or - for a fetch-only SDK (26.1);
#                               non-zero when the copied shipyard scripts cannot answer
#          lb_lookup <version>  the one matching line; return 1 when none matches, 3 when lb_offered fails
#          lb_sdk_settings_json <arch>  the SDKSettings.json shipyard gives that arch's SDK; return 1 when the
#                               SDK ships its own
# spec: tests/fetch-test.sh -- test_list_offers_10_9, test_list_hides_unregistered: an SDK is offered
#       when the copied sdk-pins.sh can fetch it and the copied registry has a short name for it;
#       test_list_offers_every_pinned_version: every version shipyard_sdk_versions lists, in its order.

lb_offered() {
  (
    . "$LONGBOAT_SHIPYARD_DIR/sdk-pins.sh"
    vers="$(shipyard_sdk_versions)" || {
      echo "longboat: the shipyard scripts in $LONGBOAT_SHIPYARD_DIR cannot list their SDK versions" >&2
      exit 1
    }
    for ver in $vers; do
      pin="$(shipyard_sdk_pin_version "$ver")" || continue
      set -- $pin
      dir="$4"
      arch=-
      for a in x86_64 arm64 i386 ppc; do
        apin="$(shipyard_sdk_pin "$a")" || continue
        [ "$apin" = "$pin" ] && { arch="$a"; break; }
      done
      # spec: shipyard's sdk-pins.sh shipyard_sdk_short -- the short name is shipyard's to give, never derived here
      short="$(shipyard_sdk_short "$ver")" || {
        echo "longboat: the shipyard scripts in $LONGBOAT_SHIPYARD_DIR give no short name for SDK $ver" >&2
        exit 1
      }
      rc=0
      sh "$LONGBOAT_SHIPYARD_DIR/product-name.sh" identifier "$short" >/dev/null || rc=$?
      case "$rc" in
        0) ;;
        1) continue ;;
        *) echo "longboat: the shipyard scripts in $LONGBOAT_SHIPYARD_DIR cannot say whether $short is registered" >&2
           exit 1 ;;
      esac
      echo "$ver $short $arch $dir"
    done
  )
}

lb_lookup() {
  [ -n "$1" ] || return 1
  _lb_all="$(lb_offered)" || return 3
  _lb_hit="$(printf '%s\n' "$_lb_all" | awk -v v="$1" '$1 == v { print; exit }')"
  [ -n "$_lb_hit" ] || return 1
  printf '%s\n' "$_lb_hit"
}

# spec: tests/install-test.sh test_pkg_carries_sdk_settings_json_from_a_pristine_sdk -- shipyard's
#       shipyard_sdk_settings_json is the one source of these bytes
lb_sdk_settings_json() {
  (
    . "$LONGBOAT_SHIPYARD_DIR/sdk-pins.sh"
    shipyard_sdk_settings_json "$1"
  )
}
