#!/bin/sh
# platform: host-agnostic
#   usage: . devtools.sh     (sourced; needs LIBEXEC, LONGBOAT_SHIPYARD_DIR and progress.sh; uninstall also needs
#                            uninstall.sh)
#          <kind> is xcode, clt or webkit: Apple's Xcode, or Apple's Command Line Tools, that run on Mavericks,
#          or a period WebKit set (src/webkit.sh)
#          lb_dt_pins <kind>            the pin file: LONGBOAT_PINS_DIR/<kind>.tsv, else the shipped
#                                       LIBEXEC/pins/<kind>.tsv, else the checkout's <kind>/pins.tsv
#          lb_dt_offered <kind>         one line per offered version, from its first pin row:
#                                       <version> <short> <url> <sha256> <bytes> <expanded_bytes> <min_os>;
#                                       non-zero when the copied registry cannot answer
#          lb_dt_lookup <kind> <ver>    the one matching line; return 1 when none matches, 3 when lb_dt_offered fails
#          lb_dt_files <kind> <ver>     every pin row of <ver>, in file order, as <url> <sha256>
#          lb_dt_list <kind>            <version> <short> installed|available, one per offered version;
#                                       webkit's lines carry the set's OS after <short>
#          lb_dt_fetch <kind> <ver> <dir> [first]  fetch and verify every file of <ver> (or only its first)
#                                       into <dir>, printing each path
#          lb_dt_space <expanded_bytes> <dir>...  0 when every <dir> has 4 times <expanded_bytes> free
#          lb_dt_min_os <what> <min_os> 0 when this Mac's OS X is <min_os> or later
#          lb_dt_signatures <n> <label> <check> <arg>...  step <n> runs <check> <arg>... (pkgutil's signature
#                                       check) unless Apple's certificate has expired or this is not a Mac;
#                                       then it notes the skip, and the sha256 pins alone decide
#          lb_dt_expired                0 once Apple's signing certificate has expired (2029-04-14, UTC)
#          lb_dt_uninstall <kind> <ver> [<as typed>] runs the installed mavergreen helper's uninstall for <ver>'s product;
#                                       its root hint names the set as typed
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
    webkit) printf 'WebKit %s\n' "$2" ;;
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
  _lb_kind="$1"
  printf '%s\n' "$_lb_all" | while read -r _lb_v _lb_s _lb_url _lb_sha _lb_bytes _lb_xbytes _lb_os; do
    # spec: tests/webkit-test.sh test_list_shows_sets_with_their_os -- a set is named by its OS as much as by its version
    if [ "$_lb_kind" = webkit ]; then _lb_col=" $_lb_os"; else _lb_col=""; fi
    if [ -f "${LONGBOAT_ROOT:-}/usr/local/mavergreen/$_lb_s/mavergreen.plist" ]; then
      echo "$_lb_v $_lb_s$_lb_col installed"
    else
      echo "$_lb_v $_lb_s$_lb_col available"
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
#       A cached file that fails its pin is deleted by shipyard; it is then downloaded afresh, once, in the same
#       run (test_fetch_replaces_a_bad_cached_file). shipyard downloads into .<name>.XXXXXX beside it: one left by
#       an interrupted run is swept once a day old, since a live download keeps touching its file
#       (test_fetch_sweeps_stale_partial_downloads), and this run's own is removed if it is interrupted.
lb_dt_fetch() {
  lb_dt_need "$1" "$2" >/dev/null || return
  mkdir -p "$3" || return 1
  (
    . "$LONGBOAT_SHIPYARD_DIR/mavericks_fetch.sh"
    lb_dt_files "$1" "$2" | if [ "${4:-}" = first ]; then head -n 1; else cat; fi | while read -r _lb_url _lb_sha; do
      _lb_name="${_lb_url##*/}"
      find "$3" -maxdepth 1 -type f -name ".$_lb_name.*" -mtime +0 -exec rm -f {} + 2>/dev/null
      _lb_before="$(ls -a "$3" | grep -F ".$_lb_name." || true)"
      trap 'ls -a "$3" | grep -F ".$_lb_name." | grep -vxF "$_lb_before" | while IFS= read -r _lb_t; do rm -f "$3/$_lb_t"; done; exit 1' HUP INT TERM
      if [ -f "$3/$_lb_name" ]; then
        shipyard_fetch_verified "$_lb_url" "$_lb_sha" "$3" "$_lb_name" >&2 \
          || shipyard_fetch_verified "$_lb_url" "$_lb_sha" "$3" "$_lb_name" >&2 || exit 1
      else
        shipyard_fetch_verified "$_lb_url" "$_lb_sha" "$3" "$_lb_name" >&2 || exit 1
      fi
      trap - HUP INT TERM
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

# spec: tests/devtools-test.sh test_space_refuses_with_the_number -- the .dmg, the unpacked tree, the pkg
#       staging, and the copy set_install_floor.sh unpacks of each part to read it can all exist at once, so it
#       asks for 4 times the expanded size, in decimal GB
lb_dt_space() {
  _lb_exp="$1"
  shift
  for _lb_d in "$@"; do
    _lb_probe="$_lb_d"
    while [ ! -d "$_lb_probe" ]; do _lb_probe="$(dirname "$_lb_probe")"; done
    _lb_avail="$(df -Pk "$_lb_probe" | tail -n 1 | awk '{ print $4 }')"
    _lb_msg="$(awk -v e="$_lb_exp" -v a="$_lb_avail" 'BEGIN {
        need = 4 * e; have = a * 1024
        if (have >= need) exit 0
        g = need / 1e9; ng = (g == int(g)) ? g : int(g) + 1
        printf "%d %d\n", ng, int(have / 1e9); exit 1 }')" && continue
    set -- $_lb_msg
    echo "longboat: needs $1 GB free in $_lb_d, has $2 GB" >&2
    return 1
  done
}

lb_dt_min_os() {
  # platform: guarded macOS-only call -- every caller runs lb_macos_only first
  _lb_os="$(sw_vers -productVersion)" || return 1
  [ "$(. "$LONGBOAT_SHIPYARD_DIR/lib/vercmp.sh"; ver_cmp "$_lb_os" "$2")" -ge 0 ] && return 0
  echo "longboat: $1 needs OS X $2 or later; this Mac has $_lb_os" >&2
  return 1
}

lb_dt_uninstall() {
  { [ $# -eq 2 ] || [ $# -eq 3 ]; } && [ -n "$2" ] || { echo "usage: longboat $1 uninstall <version>" >&2; return 2; }
  _lb_typed="${3:-$2}"
  _lb_line="$(lb_dt_need "$1" "$2")" || return
  set -- "$1" "$2" $_lb_line
  [ "$(id -u)" -eq 0 ] || {
    echo "longboat: removing $(lb_dt_what "$1" "$2") needs root: sudo longboat $1 uninstall $_lb_typed" >&2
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

# spec: tests/xcode-install-test.sh, tests/clt-install-test.sh -- lb_dt_prepare <kind> <ver> <short> <pkgonly> [<as typed>]:
#       what every install needs before its first step, as src/install.sh's lb_install finds it for an SDK:
#       root unless --pkg-only, Longboat's own version and time to stamp the pkg with, the pinned shipyard
#       version as its base, the product's identifier, and the cache. Sets _lb_lbver, _lb_base, _lb_id and
#       _lb_cache, and makes the caller's _lb_pkgonly absolute; the root hint names the set as the user
#       typed it (<as typed>, else <ver>); exit 2 on a usage-level problem, 1 when the registry cannot
#       answer.
lb_dt_prepare() {
  if [ -z "$4" ] && [ "$(id -u)" -ne 0 ]; then
    echo "longboat: installing $(lb_dt_what "$1" "$2") needs root: sudo longboat $1 install ${5:-$2}" >&2
    return 2
  fi
  _lb_lbver="$(lb_own_version)" || {
    echo "longboat: no VERSION file beside install.sh and LONGBOAT_VERSION is not set; cannot version the pkg" >&2
    return 2
  }
  _lb_base="$(lb_shipyard_version)" || {
    echo "longboat: cannot find the pinned shipyard version (SHIPYARD_VERSION)" >&2
    return 2
  }
  if [ -z "${SOURCE_DATE_EPOCH:-}" ]; then
    SOURCE_DATE_EPOCH="$(lb_own_epoch)" || {
      echo "longboat: no SOURCE_DATE_EPOCH file beside install.sh and SOURCE_DATE_EPOCH is not set; cannot stamp the pkg" >&2
      return 2
    }
  fi
  export SOURCE_DATE_EPOCH
  _lb_id="$(sh "$LONGBOAT_SHIPYARD_DIR/product-name.sh" identifier "$3")" || return 1
  if [ -n "$4" ]; then
    # spec: tests/clt-install-test.sh test_pkg_only_takes_a_relative_dir -- later steps change directory
    mkdir -p "$4" && _lb_pkgonly="$(cd "$4" && pwd)" || return 1
    _lb_cache="$_lb_pkgonly/cache"
  else
    _lb_cache="${LONGBOAT_ROOT:-}/usr/local/mavergreen/var/longboat"
  fi
  STEVEDORE_CACHE="${STEVEDORE_CACHE:-$_lb_cache/stevedore}"
  export STEVEDORE_CACHE
}

# platform: lb_dt_bytes <path> is its size on disk in bytes; ditto --norsrc expands HFS+ compression, so this
#       is never less than what a BOM counts for it
lb_dt_bytes() { du -sk "$1" | awk '{ printf "%.0f\n", $1 * 1024 }'; }

# spec: tests/xcode-install-test.sh test_large_xcode_splits_into_parts, test_a_subtree_over_the_limit_refuses --
#       lb_dt_split <work> <rel>: a pkg's BOM records its payload's size in 32 bits, so a component holds at most
#       4 GiB. While <work>/root is over the limit, move the largest directory under <work>/root/<rel> into a part
#       root, <work>/part-<N>/, N from 2, first that has room (shipyard's ruling: split by subtree, disjoint
#       parts). Refuses when one directory alone is over the limit, or when the rest still is.
#       LONGBOAT_PART_BYTES lowers the limit, for tests; it can only make parts smaller.
lb_dt_split() {
  _lb_lim=4000000000
  case "${LONGBOAT_PART_BYTES:-}" in ''|*[!0-9]*) ;; *) [ "$LONGBOAT_PART_BYTES" -lt "$_lb_lim" ] && _lb_lim="$LONGBOAT_PART_BYTES" ;; esac
  _lb_n=1
  [ "$(lb_dt_bytes "$1/root")" -gt "$_lb_lim" ] || return 0
  [ -d "$1/root/$2" ] || { echo "longboat: $2 is over the $_lb_lim-byte part limit and has nothing to split off" >&2; return 1; }
  _lb_tab="$(printf '\t')"
  (cd "$1/root/$2" && for _lb_c in */; do printf '%s\t%s\n' "$(du -sk "$_lb_c" | cut -f1)" "${_lb_c%/}"; done) \
    | sort -t "$_lb_tab" -k1,1nr -k2 | cut -f2- > "$1/split.order" || return 1
  while IFS= read -r _lb_d; do
    [ "$(lb_dt_bytes "$1/root")" -gt "$_lb_lim" ] || break
    _lb_sz="$(lb_dt_bytes "$1/root/$2/$_lb_d")"
    [ "$_lb_sz" -le "$_lb_lim" ] || { echo "longboat: $2/$_lb_d alone is over the $_lb_lim-byte part limit" >&2; return 1; }
    _lb_k=2 _lb_to=""
    while [ "$_lb_k" -le "$_lb_n" ]; do
      if [ $(($(lb_dt_bytes "$1/part-$_lb_k") + _lb_sz)) -le "$_lb_lim" ]; then _lb_to="$_lb_k"; break; fi
      _lb_k=$((_lb_k + 1))
    done
    [ -n "$_lb_to" ] || { _lb_n=$((_lb_n + 1)); _lb_to="$_lb_n"; }
    mkdir -p "$1/part-$_lb_to/$2" && mv "$1/root/$2/$_lb_d" "$1/part-$_lb_to/$2/" || return 1
  done < "$1/split.order"
  rm -f "$1/split.order"
  [ "$(lb_dt_bytes "$1/root")" -le "$_lb_lim" ] || { echo "longboat: what is left outside $2 is over the $_lb_lim-byte part limit" >&2; return 1; }
}

# spec: tests/xcode-install-test.sh test_pkg_only_builds_xcode_pkg -- lb_dt_pkg <work> <short> <name> <id> <lbver> [<rel>]
#       stages <work>/root as the product <short>, splits it at <rel> if it is over a component's limit
#       (lb_dt_split), and builds <work>/component.pkg and a scriptless <work>/part-<N>.pkg, identifier
#       <id>.part-<N>, per part; each tree is removed once its component holds it, since an Xcode is gigabytes
lb_dt_pkg() {
  # spec: tests/xcode-install-test.sh test_large_xcode_splits_into_parts -- a part's directories are made fresh by
  #       lb_dt_split, and must install world-readable whatever root's umask is
  umask 022
  sh "$LONGBOAT_SHIPYARD_DIR/stage_product.sh" --stage "$1/root" --product "$2" --name "$3" \
    --version "$5" --scripts-out "$1/scripts" || return 1
  if [ -n "${6:-}" ]; then lb_dt_split "$1" "$6" || return 1; fi
  sh "$LONGBOAT_SHIPYARD_DIR/build_component_pkg.sh" --root "$1/root" --identifier "$4" --version "$5" \
    --install-location / --scripts "$1/scripts" --out "$1/component.pkg" >/dev/null || return 1
  rm -rf "$1/root"
  _lb_k=2
  while [ -d "$1/part-$_lb_k" ]; do
    sh "$LONGBOAT_SHIPYARD_DIR/build_component_pkg.sh" --root "$1/part-$_lb_k" --identifier "$4.part-$_lb_k" \
      --version "$5" --install-location / --out "$1/part-$_lb_k.pkg" >/dev/null || return 1
    rm -rf "$1/part-$_lb_k"
    _lb_k=$((_lb_k + 1))
  done
}

# spec: src/devtools.sh lb_dt_floor <work> <short> <title> <id> <lbver> <base> -- the product archive
#       <work>/<short>-<lbver>.pkg with the family's 10.9.5 floor, from <work>/component.pkg and then each
#       <work>/part-<N>.pkg in order, then removes them
lb_dt_floor() {
  set -- "$@" --component "$1/component.pkg"
  _lb_k=2
  while [ -f "$1/part-$_lb_k.pkg" ]; do set -- "$@" --component "$1/part-$_lb_k.pkg"; _lb_k=$((_lb_k + 1)); done
  _lb_fw="$1" _lb_fs="$2" _lb_ft="$3" _lb_fi="$4" _lb_fv="$5" _lb_fb="$6"
  shift 6
  sh "$LONGBOAT_SHIPYARD_DIR/set_install_floor.sh" --identifier "$_lb_fi" --title "$_lb_ft" \
    "$@" --out "$_lb_fw/$_lb_fs-$_lb_fv.pkg" --min-os 10.9.5 \
    --base-version "$_lb_fb" --require-scripts || return 1
  rm -f "$_lb_fw/component.pkg" "$_lb_fw"/part-*.pkg
}

# spec: src/devtools.sh lb_dt_deliver <n> <work> <short> <lbver> <pkgonly>: with --pkg-only, move the pkg there and print its
#       path; else install it as step <n>, as src/install.sh does for an SDK
lb_dt_deliver() {
  _lb_pkg="$2/$3-$4.pkg"
  if [ -n "$5" ]; then
    mkdir -p "$5" && mv "$_lb_pkg" "$5/" || return 1
    printf '%s/%s-%s.pkg\n' "$5" "$3" "$4"
    return 0
  fi
  lb_step_start "$1" installing
  # platform: guarded macOS-only call -- every caller runs lb_macos_only first
  { installer -verboseR -pkg "$_lb_pkg" -target /; echo $? > "$2/installer.rc"; } 2>&1 | lb_installer_bar "$1" installing
  read -r _lb_irc 2>/dev/null < "$2/installer.rc" || _lb_irc=1
  case "$_lb_irc" in 0) ;; *) _lb_irc=1 ;; esac
  lb_step_end "$1" installing "$_lb_irc"
  [ "$_lb_irc" -eq 0 ]
}

# spec: tests/xcode-install-test.sh, tests/clt-install-test.sh -- lb_dt_unlink <dir>: every hard-linked file
#       under <dir> becomes a file of its own, same bytes and mode, since the family's pkg builder (stevedore)
#       refuses hard links and Apple's Xcode and CLTools payloads hold them. xcode install runs it before
#       checking Apple's code signature, so that check covers the tree it packages; a CLT pkg's signature is
#       checked before it is unpacked.
lb_dt_unlink() {
  find "$1" -type f -links +1 -exec sh -c '
    for f; do cp -p "$f" "$f.longboat-unlink" && mv -f "$f.longboat-unlink" "$f" || exit 1; done' sh {} +
}

# spec: tests/xcode-install-test.sh test_pkg_only_builds_xcode_pkg, tests/webkit-layer-test.sh test_dmg_in_pkg --
#       lb_dt_attach <image> <mountpoint>: the one way Longboat attaches an image: read-only, unverified (its sha256
#       pin already vouched for it), never shown in the Finder, at <mountpoint>, made if need be
lb_dt_attach() {
  mkdir -p "$2" || return 1
  # platform: guarded macOS-only call -- every caller runs lb_macos_only or checks uname -s is Darwin first
  hdiutil attach -quiet -readonly -nobrowse -noverify -noautoopen -mountpoint "$2" "$1" || {
    echo "longboat: cannot attach $1" >&2
    return 1
  }
}

# spec: tests/devtools-test.sh test_stale_work_dir_with_nested_images_is_swept -- lb_dt_attached <dir>: the mount
#       points of the images attached under <dir>, deepest first, and at one depth the highest-numbered first: an
#       image opened from inside another's volume is attached after it, at the next number (src/webkit.sh mounts
#       at mnt/<layer>/<n>), so it goes first, whatever order hdiutil info lists them in. hdiutil reports the
#       physical path (/private/var/folders/...), so <dir> is resolved first. Prints nothing off a Mac.
lb_dt_attached() {
  [ "$(uname -s)" = Darwin ] && [ -d "$1" ] || return 0
  _lb_dp="$(cd "$1" && pwd -P)/" || return 0
  # platform: guarded macOS-only call -- uname -s is Darwin
  hdiutil info 2>/dev/null | awk -F '\t' -v p="$_lb_dp" '
    /^\/dev\// && index($NF, p) == 1 {
      m = $NF; n = split(m, c, "/"); k = (c[n] ~ /^[0-9]+$/) ? c[n] : -1
      printf "%d\t%d\t%s\n", n, k, m
    }' | sort -t "$(printf '\t')" -k1,1nr -k2,2nr | cut -f3-
}

# spec: tests/devtools-test.sh test_stale_work_dir_with_nested_images_is_swept, tests/webkit-layer-test.sh
#       test_interrupt_detaches_and_cleans -- lb_dt_detach_under <dir>: detaches every image attached under <dir>
#       in lb_dt_attached's order, then once more, forcing any that would not go; 0 when none is left
lb_dt_detach_under() {
  for _lb_pass in 1 2; do
    lb_dt_attached "$1" | while IFS= read -r _lb_dm; do
      # platform: guarded macOS-only call -- lb_dt_attached lists nothing unless uname -s is Darwin
      hdiutil detach -quiet "$_lb_dm" 2>/dev/null && continue
      # platform: guarded macOS-only call -- lb_dt_attached lists nothing unless uname -s is Darwin
      [ "$_lb_pass" -eq 1 ] || hdiutil detach -quiet -force "$_lb_dm" 2>/dev/null || :
    done
  done
  [ -z "$(lb_dt_attached "$1")" ]
}

# spec: tests/xcode-install-test.sh test_stale_work_dirs_are_swept, tests/devtools-test.sh
#       test_stale_work_dir_with_nested_images_is_swept -- lb_dt_workdir <kind>: a fresh work dir,
#       ${TMPDIR}/longboat-<kind>.<pid>.XXXXXX. Before making it, any such dir whose run is gone (killed, so its
#       trap never ran) has every image still attached in it detached, and is removed; one an image will not
#       leave is kept rather than emptied through the mount.
lb_dt_workdir() {
  for _lb_old in "${TMPDIR:-/tmp}"/longboat-"$1".*.*; do
    [ -d "$_lb_old" ] || continue
    _lb_pid="${_lb_old##*/longboat-$1.}"; _lb_pid="${_lb_pid%%.*}"
    case "$_lb_pid" in ''|*[!0-9]*) continue ;; esac
    ! kill -0 "$_lb_pid" 2>/dev/null || continue
    lb_dt_detach_under "$_lb_old" || continue
    rm -rf "$_lb_old"
  done
  mktemp -d "${TMPDIR:-/tmp}/longboat-$1.$$.XXXXXX"
}

# spec: tests/webkit-fetch-test.sh test_signature_before_expiry, test_signature_after_expiry, tests/clt-install-test.sh
#       test_signature_after_expiry, test_system_signature_after_expiry -- 2029-04-14, the expiry of the "Software
#       Update" leaf certificate (SHA1 75:86:00:B2...) that signs both Apple's 2019 Software Update pkgs of the WebKit
#       sets and the Command Line Tools 6.2 pkgs: before it, pkgutil must say "signed Apple Software"; on and after
#       it, the check is skipped with a note. Today comes from date, in UTC; off a Mac there is no pkgutil, so the
#       pins decide there too.
_lb_dt_expiry=2029-04-14

# spec: tests/clt-install-test.sh test_system_signature_after_expiry -- lb_dt_expired: 0 on and after the expiry, 1 before it, 2 when date gives no YYYY-MM-DD
lb_dt_expired() {
  _lb_today="$(date -u +%Y-%m-%d)" || return 2
  case "$_lb_today" in
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) ;;
    *) echo "longboat: date gave '$_lb_today' for today, not YYYY-MM-DD" >&2; return 2 ;;
  esac
  [ "$(echo "$_lb_today" | tr -d -)" -ge "$(echo "$_lb_dt_expiry" | tr -d -)" ]
}

lb_dt_signatures() {
  _lb_gn="$1" _lb_gl="$2"
  shift 2
  _lb_grc=0
  lb_dt_expired || _lb_grc=$?
  if [ "$_lb_grc" -eq 0 ]; then
    lb_step_note "$_lb_gn" "$_lb_gl" "skipped, since Apple's signing certificate expired on $_lb_dt_expiry; the sha256 pins decide"
  elif [ "$_lb_grc" -ne 1 ]; then
    return 1
  elif [ "$(uname -s)" != Darwin ]; then
    lb_step_note "$_lb_gn" "$_lb_gl" "skipped, since only a Mac's pkgutil checks them; the sha256 pins decide"
  else
    lb_step_run "$_lb_gn" "$_lb_gl" "$@"
  fi
}
