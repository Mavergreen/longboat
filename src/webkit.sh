#!/bin/sh
# platform: host-agnostic
#   usage: . webkit.sh     (sourced; needs devtools.sh and LIBEXEC)
#          lb_wk_resolve <os-or-version>  prints the set's version; exit 2 naming the offered sets when none
#                                         matches, 1 when lb_dt_offered cannot answer
#          lb_wk_dir <short>              prints the set's recipe dir
#          lb_wk_recipe <short>           prints the set's recipe, normalized: one directive per line, its fields
#                                         tab-separated, comments and blank lines gone; layer lines always have four
#                                         fields (layer, file, member chain, no-macho), the last two empty when
#                                         absent, so split them on tabs (awk -F, cut), not with read; exit 1 naming
#                                         the line when one does not parse
#          lb_wk_layer <file> <chain> <root> <outdir> <take>...
#                                         opens <file> and each '>'-separated member of <chain> in turn, then
#                                         extracts only the <take> paths (under <root>, if set) into <outdir>,
#                                         keeping symlinks and modes; <outdir> must be new or empty. Its scratch
#                                         is in the work dir _lb_ww, which the caller makes with lb_dt_workdir
#                                         webkit, trapping lb_wk_cleanup, before the first layer
#          lb_wk_cleanup                  detaches every image attached under the work dir and removes it; safe to
#                                         call again, and from a trap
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

# spec: tests/webkit-layer-test.sh test_recipe_normalizes, test_recipe_refuses_a_bad_line -- webkit/<short>/recipe:
#       layer, root, take, drop and note. A line whose first non-blank character is # is a comment, so a note or
#       reason may hold one. The directive is the first word, ended by any run of spaces or tabs; the rest of the
#       line is split on tabs (a run of them is one separator) when the line holds a tab anywhere, the one after
#       the directive included, else on runs of spaces; so "take<tab>Library/Widgets/Web Clip.wdgt" is one path,
#       though its rest holds no tab, since trailing whitespace is trimmed and a tab could not follow it. A note's text and
#       a drop's reason are the rest of the line. A take or root line with more than one path, or a drop without
#       a reason, is refused, so a path split at its space never passes for a shorter one.
lb_wk_recipe() {
  _lb_rf="$(lb_wk_dir "$1")/recipe"
  [ -f "$_lb_rf" ] || { echo "longboat: no recipe at $_lb_rf" >&2; return 1; }
  awk -v f="$_lb_rf" '
    function bad(why) { printf "longboat: %s line %d: %s: %s\n", f, NR, why, $0 | "cat 1>&2"; err = 1; exit 1 }
    function pop(   i, h) {
      i = index(rest, tabs ? "\t" : " ")
      if (!i) { h = rest; rest = "" } else { h = substr(rest, 1, i - 1); rest = substr(rest, i + 1) }
      if (tabs) { sub(/^\t+/, "", rest); sub(/^ +/, "", rest); sub(/ +$/, "", h) } else sub(/^ +/, "", rest)
      return h
    }
    { sub(/^[ \t]+/, ""); sub(/[ \t]+$/, "") }
    /^#/ || $0 == "" { next }
    {
      d = $1; rest = substr($0, length(d) + 1); sub(/^[ \t]+/, "", rest); tabs = index($0, "\t") > 0
      if (d == "layer") {
        n = 0; while (rest != "") w[++n] = pop()
        flag = ""; chain = ""
        if (n >= 2 && w[n] == "no-macho") { flag = "no-macho"; n-- }
        if (n < 1 || n > 2) bad("layer takes <file> [<member>[><member>...]] [no-macho]")
        if (n == 2) chain = w[2]
        out[++o] = "layer\t" w[1] "\t" chain "\t" flag; layers++
      } else if (d == "take" || d == "root" || d == "drop") {
        if (!layers) bad(d " comes before any layer")
        p = pop()
        if (p == "") bad(d " needs a path")
        if (d == "drop") {
          if (rest == "") bad("drop takes <path> <reason>; a path with a space needs tabs around it")
          out[++o] = "drop\t" p "\t" rest
        } else {
          if (rest != "") bad(d " takes one path; a path with a space needs a tab before it")
          out[++o] = d "\t" p
        }
      } else if (d == "note") {
        if (rest == "") bad("note needs text")
        out[++o] = "note\t" rest
      } else bad("unknown directive")
    }
    END { if (err) exit 1; for (i = 1; i <= o; i++) print out[i] }' "$_lb_rf"
}

# spec: tests/webkit-layer-test.sh -- a container's type comes from its magic bytes, never its name. The leading
#       magic is read first: a pkg whose last member is a stored DMG ends in that DMG's koly trailer
#       (test_dmg_in_pkg). ustar at offset 257 is a plain tarball, which a decompressed stream may be.
_lb_wk_kind() {
  if [ -d "$1" ]; then echo dir; return 0; fi
  [ -f "$1" ] || { echo none; return 0; }
  case "$(od -An -tx1 -N6 "$1" | tr -d ' \n')" in
    78617221*) echo xar ;;
    1f8b*) echo gzip ;;
    425a68*) echo bzip2 ;;
    303730373037|303730373031) echo cpio ;;
    fd377a585a00) echo xz ;;
    *) if [ "$(tail -c 512 "$1" | head -c 4)" = koly ]; then echo udif
       elif [ "$(dd if="$1" bs=1 skip=257 count=5 2>/dev/null)" = ustar ]; then echo tar
       else echo unknown; fi ;;
  esac
}

# spec: tests/webkit-layer-test.sh test_interrupt_detaches_and_cleans, test_layer_leaves_no_scratch_behind --
#       an interrupted assembly leaves no image attached and no work tree. A dir an image would not detach from
#       is left, not emptied through the mount.
lb_wk_cleanup() {
  [ -n "${_lb_ww:-}" ] || return 0
  if lb_dt_detach_under "$_lb_ww"; then
    rm -rf "$_lb_ww"
  else
    echo "longboat: left $_lb_ww, since an image in it would not detach" >&2
  fi
  _lb_ww=""
}

# spec: tests/webkit-layer-test.sh test_linux_without_bsdtar_refuses -- on Linux, a DMG takes 7-Zip
_lb_wk_7z() {
  command -v 7zz 2>/dev/null || command -v 7z 2>/dev/null || {
    echo "longboat: $_lb_lf holds a disk image, and opening one here needs 7z or 7zz (7-Zip);" \
      "install it and try again" >&2
    return 1
  }
}

# spec: tests/webkit-layer-test.sh test_linux_dmg_with_7zip -- 7-Zip names every entry of an HFS+ image under its
#       volume name, which is the one top-level entry it lists, wherever in the listing it comes
_lb_wk_volume() {
  _lb_vol="$("$_lb_7zc" l -ba -slt "$1" | sed -n 's/^Path = //p' | grep -v / | head -n 1)"
  [ -n "$_lb_vol" ] || { echo "longboat: 7-Zip finds no volume in $1, opened from $_lb_lf" >&2; return 1; }
}

# spec: tests/webkit-layer-test.sh test_dmg_in_pkg, tests/devtools-test.sh
#       test_stale_work_dir_with_nested_images_is_swept -- at mnt/<layer>/<n> under the work dir, numbered in
#       attach order, so lb_dt_detach_under (the trap's, and the next run's sweep of a killed one) detaches an
#       image opened from another's volume before that one
_lb_wk_attach() {
  _lb_mc=$((_lb_mc + 1))
  _lb_mnt="$_lb_lm/$_lb_mc"
  lb_dt_attach "$1" "$_lb_mnt" || { echo "longboat: $1 was opened from $_lb_lf" >&2; return 1; }
}

# spec: tests/webkit-layer-test.sh -- _lb_wk_unpack <stream> <dest> <path>...: <path> and all under it, from a cpio
#       or tarball, compressed or not. bsdtar reads every one; on a Mac, as the spikes did, cpio reads a Payload and
#       tar a tarball (10.9's tar reads xz itself).
_lb_wk_unpack() {
  _lb_us="$1" _lb_ud="$2"
  shift 2
  mkdir -p "$_lb_ud" || return 1
  if [ "$_lb_wk_os" != Darwin ]; then
    bsdtar -xpf "$_lb_us" -C "$_lb_ud" "$@" && return 0
    echo "longboat: cannot unpack $_lb_us, opened from $_lb_lf" >&2
    return 1
  fi
  _lb_uk="$(_lb_wk_kind "$_lb_us")"
  case "$_lb_uk" in
    cpio) _lb_udc=cat ;;
    gzip|bzip2)
      "$_lb_uk" -dc < "$_lb_us" 2>/dev/null | head -c 262 > "$_lb_ls/peek"
      if [ "$(_lb_wk_kind "$_lb_ls/peek")" = cpio ]; then _lb_udc="$_lb_uk -dc"; else _lb_uk=tar; fi ;;
  esac
  case "$_lb_uk" in
    cpio|gzip|bzip2)
      for _lb_up in "$@"; do set -- "$@" "./$_lb_up" "./$_lb_up/*" "$_lb_up" "$_lb_up/*"; shift; done
      rm -f "$_lb_ls/dc.failed"
      # platform: 10.9's cpio exits 0 when a pattern matches nothing; the caller finds each path, or names it
      (cd "$_lb_ud" && { $_lb_udc "$_lb_us" || : > "$_lb_ls/dc.failed"; } | cpio -idm "$@" 2>"$_lb_ls/cpio.err") \
        && [ ! -f "$_lb_ls/dc.failed" ] || {
        echo "longboat: cannot unpack $_lb_us, opened from $_lb_lf: $(cat "$_lb_ls/cpio.err")" >&2
        return 1
      } ;;
    tar|xz)
      tar -xpf "$_lb_us" -C "$_lb_ud" "$@" || {
        echo "longboat: cannot unpack $_lb_us, opened from $_lb_lf" >&2
        return 1
      } ;;
    *) echo "longboat: $_lb_us, opened from $_lb_lf, is neither a cpio nor a tarball" >&2; return 1 ;;
  esac
}

# spec: tests/webkit-layer-test.sh test_nested_component_bzip2_payload, test_dmg_in_pkg,
#       test_member_inside_a_tarball -- _lb_wk_member <container> <member> <dir>: sets _lb_cur to <member> of
#       <container>, a xar member, a path in a DMG's volume, or a tarball's member, unpacked into <dir> unless it is
#       in an attached volume
_lb_wk_member() {
  _lb_mk="$(_lb_wk_kind "$1")"
  mkdir -p "$3" || return 1
  case "$_lb_mk" in
    xar)
      if [ "$_lb_wk_os" = Darwin ]; then
        # platform: guarded macOS-only call -- _lb_wk_os is Darwin
        (cd "$3" && xar -xf "$1" "$2") || { echo "longboat: cannot take $2 out of $1" >&2; return 1; }
      else
        bsdtar -xf "$1" -C "$3" "$2" || { echo "longboat: cannot take $2 out of $1" >&2; return 1; }
      fi
      _lb_cur="$3/$2" ;;
    udif)
      if [ "$_lb_wk_os" = Darwin ]; then
        _lb_wk_attach "$1" || return 1
        _lb_cur="$_lb_mnt/$2"
      else
        _lb_7zc="$(_lb_wk_7z)" || return 1
        _lb_wk_volume "$1" || return 1
        "$_lb_7zc" x -y -snl -sns- -o"$3" "$1" "$_lb_vol/$2" >/dev/null || {
          echo "longboat: cannot take $2 out of $1" >&2
          return 1
        }
        _lb_cur="$3/$_lb_vol/$2"
      fi ;;
    cpio|gzip|bzip2|xz|tar)
      _lb_wk_unpack "$1" "$3" "$2" || return 1
      _lb_cur="$3/$2" ;;
    dir) _lb_cur="$1/$2" ;;
    *) echo "longboat: $1, opened from $_lb_lf, is no container Longboat can open" >&2; return 1 ;;
  esac
  [ -e "$_lb_cur" ] || [ -h "$_lb_cur" ] || {
    echo "longboat: $_lb_lf holds no $2 where its recipe says" >&2
    return 1
  }
}

# spec: tests/webkit-layer-test.sh test_only_taken_paths_are_extracted -- _lb_wk_place <base> <take>...: each
#       <base>/<root>/<take> into <outdir>/<take>; moved when it is scratch, copied out of an attached volume (a take
#       that is itself a symlink stays one). <outdir> started empty, so a take already there came in
#       with an earlier take that holds it.
_lb_wk_place() {
  _lb_pb="$1"
  shift
  for _lb_pt in "$@"; do
    _lb_ps="$_lb_pb/${_lb_lr:+$_lb_lr/}$_lb_pt"
    _lb_pd="$_lb_lo/$_lb_pt"
    if [ -e "$_lb_pd" ] || [ -h "$_lb_pd" ]; then
      continue
    elif [ ! -e "$_lb_ps" ] && [ ! -h "$_lb_ps" ]; then
      echo "longboat: $_lb_lf holds no ${_lb_lr:+$_lb_lr/}$_lb_pt" >&2
      return 1
    fi
    mkdir -p "$(dirname "$_lb_pd")" || return 1
    case "$_lb_ps" in
      "$_lb_ls"/*) mv "$_lb_ps" "$_lb_pd" || return 1 ;;
      *) if [ -h "$_lb_ps" ]; then
           ln -s "$(readlink "$_lb_ps")" "$_lb_pd" || return 1
         else
           # platform: guarded macOS-only call -- only an attached volume is outside the scratch, and only on a Mac
           ditto --norsrc --noextattr --noacl "$_lb_ps" "$_lb_pd" || return 1
         fi ;;
    esac
  done
}

# spec: tests/webkit-layer-test.sh -- _lb_wk_take <container> <take>...: the chain's end, a cpio Payload, a tarball,
#       a DMG's volume or a directory
_lb_wk_take() {
  _lb_tc="$1"
  shift
  case "$(_lb_wk_kind "$_lb_tc")" in
    dir) _lb_wk_place "$_lb_tc" "$@" ;;
    udif)
      if [ "$_lb_wk_os" = Darwin ]; then
        _lb_wk_attach "$_lb_tc" && _lb_wk_place "$_lb_mnt" "$@"
      else
        _lb_7zc="$(_lb_wk_7z)" || return 1
        _lb_wk_volume "$_lb_tc" || return 1
        _lb_tp="$_lb_vol/${_lb_lr:+$_lb_lr/}"
        for _lb_t in "$@"; do set -- "$@" "$_lb_tp$_lb_t"; shift; done
        "$_lb_7zc" x -y -snl -sns- -o"$_lb_ls/x" "$_lb_tc" "$@" >/dev/null || {
          echo "longboat: cannot unpack $_lb_tc, opened from $_lb_lf" >&2
          return 1
        }
        for _lb_t in "$@"; do set -- "$@" "${_lb_t#"$_lb_tp"}"; shift; done
        _lb_wk_place "$_lb_ls/x/$_lb_vol" "$@"
      fi ;;
    cpio|gzip|bzip2|xz|tar)
      _lb_tp="${_lb_lr:+$_lb_lr/}"
      for _lb_t in "$@"; do set -- "$@" "$_lb_tp$_lb_t"; shift; done
      _lb_wk_unpack "$_lb_tc" "$_lb_ls/x" "$@" || return 1
      for _lb_t in "$@"; do set -- "$@" "${_lb_t#"$_lb_tp"}"; shift; done
      _lb_wk_place "$_lb_ls/x" "$@" ;;
    *) echo "longboat: $_lb_tc, opened from $_lb_lf, is neither a Payload, a disk image nor a tarball" >&2
       return 1 ;;
  esac
}

# spec: tests/webkit-layer-test.sh test_layer_needs_a_relative_take -- a take, root or member: relative, no . or ..
#       step, and no character cpio, bsdtar or 7-Zip would read as a pattern
_lb_wk_plain() {
  case "$1" in
    ''|/*|.|..|./*|../*|*/.|*/..|*/./*|*/../*|*'*'*|*'?'*|*'['*)
      echo "longboat: lb_wk_layer: '$1' is not a plain path inside the layer" >&2
      return 1 ;;
  esac
}

# spec: tests/webkit-layer-test.sh test_only_taken_paths_are_extracted, test_layer_needs_a_relative_take,
#       test_layer_needs_an_empty_outdir, test_layer_needs_a_work_dir -- only the taken paths leave the layer, into a
#       dir of its own, so two names differing only in case never meet on a case-insensitive volume. No take, or a
#       take, root or member that is empty, absolute, climbs with .., or holds a pattern character cpio, bsdtar or
#       7-Zip would expand (* ? [), could let out more, so each is refused; so is an <outdir> that already holds
#       something, which could hide a take the layer lacks.
lb_wk_layer() {
  [ $# -ge 5 ] || { echo "usage: lb_wk_layer <file> <chain> <root> <outdir> <take>..." >&2; return 2; }
  _lb_wk_os="$(uname -s)"
  if [ "$_lb_wk_os" != Darwin ] && ! command -v bsdtar >/dev/null 2>&1; then
    echo "longboat: opening Apple's packages here needs bsdtar (libarchive); install it and try again" >&2
    return 1
  fi
  _lb_lf="$1" _lb_lc="$2" _lb_lr="$3" _lb_lo="$4"
  shift 4
  for _lb_t in "$@"; do _lb_wk_plain "$_lb_t" || return 2; done
  [ -z "$_lb_lr" ] || _lb_wk_plain "$_lb_lr" || return 2
  case "$_lb_lc" in *">") _lb_wk_plain "" || return 2 ;; esac
  _lb_rest="$_lb_lc"
  while [ -n "$_lb_rest" ]; do
    case "$_lb_rest" in
      *">"*) _lb_mem="${_lb_rest%%">"*}" _lb_rest="${_lb_rest#*">"}" ;;
      *) _lb_mem="$_lb_rest" _lb_rest="" ;;
    esac
    _lb_wk_plain "$_lb_mem" || return 2
  done
  [ -n "${_lb_ww:-}" ] && [ -d "$_lb_ww" ] || {
    echo "longboat: lb_wk_layer: no work dir in _lb_ww; make it with lb_dt_workdir webkit and trap lb_wk_cleanup" >&2
    return 2
  }
  case "$_lb_lf" in /*) ;; *) _lb_lf="$(pwd)/$_lb_lf" ;; esac
  case "$_lb_lo" in /*) ;; *) _lb_lo="$(pwd)/$_lb_lo" ;; esac
  if [ -e "$_lb_lo" ] || [ -h "$_lb_lo" ]; then
    [ -d "$_lb_lo" ] && [ ! -h "$_lb_lo" ] && [ -z "$(ls -A "$_lb_lo")" ] || {
      echo "longboat: lb_wk_layer: $_lb_lo must be a new or empty dir" >&2
      return 2
    }
  fi
  mkdir -p "$_lb_lo" || return 1
  _lb_ls="$(mktemp -d "$_lb_ww/layer.XXXXXX")" || return 1
  _lb_lm="$_lb_ww/mnt/${_lb_ls##*/}"
  _lb_mc=0 _lb_lrc=0
  _lb_cur="$_lb_lf" _lb_rest="$_lb_lc" _lb_n=0
  while [ -n "$_lb_rest" ] && [ "$_lb_lrc" -eq 0 ]; do
    case "$_lb_rest" in
      *">"*) _lb_mem="${_lb_rest%%">"*}" _lb_rest="${_lb_rest#*">"}" ;;
      *) _lb_mem="$_lb_rest" _lb_rest="" ;;
    esac
    _lb_n=$((_lb_n + 1))
    _lb_wk_member "$_lb_cur" "$_lb_mem" "$_lb_ls/m$_lb_n" || _lb_lrc=1
  done
  [ "$_lb_lrc" -ne 0 ] || _lb_wk_take "$_lb_cur" "$@" || _lb_lrc=1
  if lb_dt_detach_under "$_lb_lm"; then rm -rf "$_lb_lm" "$_lb_ls"; rmdir "$_lb_ww/mnt" 2>/dev/null || :; fi
  return "$_lb_lrc"
}
