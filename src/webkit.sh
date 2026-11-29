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
#          lb_wk_overlay <tree> <layerdir> <no-macho:0|1>
#                                         merges one layer dir into <tree> as Apple's Installer writes, moving its
#                                         entries (the layer dir is left to be removed); with 1, deletes its Mach-O
#                                         files first and appends their paths to <tree>.dropped; exit 1, before writing,
#                                         refusing a layer symlink that leads out of <tree> (and, after merging, one
#                                         the merge turned outward), or a path that would go through one
#          lb_wk_unsupplied <tree> <recipe-file>
#                                         exit 1 naming each <tree>.dropped path the final tree lacks and the
#                                         recipe (a file of lb_wk_recipe's output) has no drop line for
#          lb_wk_manifest <tree>          prints <tree>'s manifest
#          lb_wk_check <tree> <manifest>  exit 1 naming the first ten differing lines (- expected, + found)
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

# spec: tests/webkit-overlay-test.sh test_overlay_refuses_an_escaping_symlink -- _lb_wk_inside <tree> <path>: sets
#       _lb_rv to <path>, a dir relative to <tree>, with every symlink on it followed, one component at a time, so
#       that each step it takes stays inside <tree>: a symlink to an absolute path, or one whose .. climbs past the
#       tree's root, is refused, never followed, as is a chain of more than 40. Exit 1 refuses, naming the path; 2,
#       silently, when a step is missing or is not a dir. With a third argument, lex, a missing step is taken as a
#       dir to be made, followed by name alone until a .. climbs back out of it, so a .. after it still counts; that
#       is how a symlink's target is checked, dangling or not.
_lb_wk_inside() {
  _lb_rv="" _lb_ih=0 _lb_it="$2" _lb_ilx="" _lb_iwhy=escape
  while [ -n "$_lb_it" ]; do
    case "$_lb_it" in
      */*) _lb_ic="${_lb_it%%/*}" _lb_it="${_lb_it#*/}" ;;
      *) _lb_ic="$_lb_it" _lb_it="" ;;
    esac
    case "$_lb_ic" in
      ''|.) continue ;;
      ..)
        if [ -z "$_lb_rv" ]; then
          echo "longboat: $2 runs through a symlink that leads outside $1; refusing to write through it" >&2
          return 1
        fi
        case "$_lb_rv" in */*) _lb_rv="${_lb_rv%/*}" ;; *) _lb_rv="" ;; esac
        if [ -n "$_lb_ilx" ] && [ "${#_lb_rv}" -le "${#_lb_ireal}" ]; then _lb_ilx=""; fi
        continue ;;
    esac
    _lb_iq="${_lb_rv:+$_lb_rv/}$_lb_ic"
    if [ -n "$_lb_ilx" ]; then
      _lb_rv="$_lb_iq"
    elif [ -h "$1/$_lb_iq" ]; then
      _lb_ih=$((_lb_ih + 1))
      [ "$_lb_ih" -le 40 ] || {
        _lb_iwhy=loop
        echo "longboat: refusing $2, which runs through a loop of symlinks in $1" >&2
        return 1
      }
      _lb_il="$(readlink "$1/$_lb_iq")" || {
        _lb_iwhy=unreadable
        echo "longboat: refusing $2, since the symlink $_lb_iq in $1 cannot be read" >&2
        return 1
      }
      case "$_lb_il" in
        /*|'')
          echo "longboat: $2 runs through $_lb_iq, a symlink to '$_lb_il', outside $1; refusing to write through it" >&2
          return 1 ;;
      esac
      _lb_it="$_lb_il${_lb_it:+/$_lb_it}"
    elif [ -d "$1/$_lb_iq" ]; then
      _lb_rv="$_lb_iq"
    elif [ "${3:-}" = lex ]; then
      _lb_ilx=1 _lb_ireal="$_lb_rv" _lb_rv="$_lb_iq"
    else
      return 2
    fi
  done
}

# spec: tests/webkit-overlay-test.sh test_overlay_refuses_an_escaping_symlink,
#       test_overlay_refuses_a_link_a_later_layer_turns_outward -- _lb_wk_links <base> <where>: each symlink under
#       <base> must resolve inside it, from its own dir, following the links on the way; one to an absolute path or
#       whose .. climbs past <base> is refused, naming it, as is one in a loop of symlinks or one that cannot be read,
#       each named for its own cause. A link to nothing inside <base> is let be.
_lb_wk_links() {
  (cd "$1" && find . -type l) > "$_lb_ol" || return 1
  while IFS= read -r _lb_le; do
    _lb_le="${_lb_le#./}"
    _lb_lt="$(readlink "$1/$_lb_le")" || {
      echo "longboat: refusing $_lb_le in $2, a symlink whose target cannot be read" >&2
      return 1
    }
    case "$_lb_le" in */*) _lb_lp="${_lb_le%/*}/" ;; *) _lb_lp="" ;; esac
    _lb_iwhy=escape
    case "$_lb_lt" in
      /*|'') ;;
      *) _lb_irc=0
         _lb_wk_inside "$1" "$_lb_lp$_lb_lt" lex 2>/dev/null || _lb_irc=$?
         [ "$_lb_irc" -ne 0 ] || continue ;;
    esac
    case "$_lb_iwhy" in
      loop) _lb_lw="it runs through a loop of symlinks" ;;
      unreadable) _lb_lw="a symlink it runs through cannot be read" ;;
      *) _lb_lw="it leads outside the tree" ;;
    esac
    echo "longboat: refusing $_lb_le, a symlink to '$_lb_lt' in $2, since $_lb_lw" >&2
    return 1
  done < "$_lb_ol"
}

# spec: tests/webkit-overlay-test.sh test_no_macho_drops_binaries_keeps_resources -- the first four bytes of a thin
#       Mach-O, either byte order, 32 or 64 bits, or of a fat one
_lb_wk_macho() {
  _lb_mb="$(od -An -tx1 -N4 "$1")" || {
    echo "longboat: cannot read $1 to tell whether it is a Mach-O" >&2
    return 2
  }
  set -- $_lb_mb
  case "${1:-}${2:-}${3:-}${4:-}" in
    feedface|cefaedfe|feedfacf|cffaedfe|cafebabe) return 0 ;;
  esac
  return 1
}

# spec: tests/webkit-overlay-test.sh test_no_macho_drops_binaries_keeps_resources,
#       test_no_macho_drop_removes_the_earlier_binary -- a no-macho layer's Mach-O files are deleted from the layer
#       dir and listed in <tree>.dropped; an earlier layer's file at the same path goes too, so a binary is never
#       kept from a layer the recipe did not mean to supply it
_lb_wk_drop() {
  (cd "$2" && find . -type f) > "$_lb_ol" || return 1
  while IFS= read -r _lb_oe; do
    _lb_oe="${_lb_oe#./}"
    _lb_irc=0
    _lb_wk_macho "$2/$_lb_oe" || _lb_irc=$?
    case "$_lb_irc" in 0) ;; 1) continue ;; *) return 1 ;; esac
    rm -f "$2/$_lb_oe" || return 1
    printf '%s\n' "$_lb_oe" >> "$1.dropped" || return 1
    case "$_lb_oe" in */*) _lb_op="${_lb_oe%/*}" ;; *) _lb_op="" ;; esac
    _lb_irc=0
    _lb_wk_inside "$1" "$_lb_op" || _lb_irc=$?
    case "$_lb_irc" in
      0) _lb_od="$1/${_lb_rv:+$_lb_rv/}${_lb_oe##*/}"
         if [ -h "$_lb_od" ] || [ -f "$_lb_od" ]; then rm -f "$_lb_od" || return 1; fi ;;
      1) return 1 ;;
    esac
  done < "$_lb_ol"
}

# spec: tests/webkit-overlay-test.sh test_later_file_replaces_earlier, test_write_through_directory_symlink -- each
#       entry of the layer dir, parents first, to the place its parent resolves to inside the tree: a dir the tree
#       lacks moves whole; one the tree has (or has a symlink to, which stays) is merged into; a file or symlink
#       replaces the tree's file or symlink. A dir and a file or symlink never replace each other.
_lb_wk_merge() {
  (cd "$2" && find . ! -name .) > "$_lb_ol" || return 1
  _lb_om=""
  while IFS= read -r _lb_oe; do
    _lb_oe="${_lb_oe#./}"
    if [ -n "$_lb_om" ]; then
      case "$_lb_oe" in "$_lb_om"/*) continue ;; esac
    fi
    case "$_lb_oe" in */*) _lb_op="${_lb_oe%/*}" ;; *) _lb_op="" ;; esac
    _lb_irc=0
    _lb_wk_inside "$1" "$_lb_op" || _lb_irc=$?
    case "$_lb_irc" in
      0) ;;
      1) echo "longboat: refusing $_lb_oe, from $2" >&2; return 1 ;;
      *) echo "longboat: $_lb_oe, from $2, has no dir to go into in $1" >&2; return 1 ;;
    esac
    _lb_os="$2/$_lb_oe" _lb_od="$1/${_lb_rv:+$_lb_rv/}${_lb_oe##*/}"
    if [ -h "$_lb_os" ] || [ -f "$_lb_os" ]; then
      if [ -d "$_lb_od" ] && [ ! -h "$_lb_od" ]; then
        echo "longboat: $_lb_oe, from $2, would replace a dir in $1" >&2
        return 1
      fi
      if [ -h "$_lb_od" ] || [ -e "$_lb_od" ]; then rm -f "$_lb_od" || return 1; fi
      mv "$_lb_os" "$_lb_od" || return 1
    elif [ -d "$_lb_os" ]; then
      if [ -h "$_lb_od" ]; then
        _lb_irc=0
        _lb_wk_inside "$1" "$_lb_oe" || _lb_irc=$?
        case "$_lb_irc" in
          0) ;;
          1) echo "longboat: refusing $_lb_oe, from $2" >&2; return 1 ;;
          *) echo "longboat: $_lb_oe, from $2, is a dir, and $1 has a symlink there to no dir" >&2; return 1 ;;
        esac
      elif [ -d "$_lb_od" ]; then
        :
      elif [ -e "$_lb_od" ]; then
        echo "longboat: $_lb_oe, from $2, is a dir, and would replace a file in $1" >&2
        return 1
      else
        mv "$_lb_os" "$_lb_od" || return 1
        _lb_om="$_lb_oe"
      fi
    else
      echo "longboat: $_lb_oe, from $2, is neither a file, a dir nor a symlink" >&2
      return 1
    fi
  done < "$_lb_ol"
}

# spec: tests/webkit-overlay-test.sh -- Apple's Installer writes a later layer over an earlier one: a later file
#       replaces an earlier one, and a path through an earlier layer's directory symlink is written through it, the
#       symlink kept. A step out of the tree is refused before anything is written there. The layer dir's entries
#       move into the tree, so it is left to be removed.
lb_wk_overlay() {
  [ $# -eq 3 ] && [ -d "${2:-}" ] && { [ "$3" = 0 ] || [ "$3" = 1 ]; } || {
    echo "usage: lb_wk_overlay <tree> <layerdir> <no-macho:0|1>" >&2
    return 2
  }
  _lb_otree="${1%/}"
  _lb_ol="$(mktemp "${TMPDIR:-/tmp}/longboat-overlay.XXXXXX")" || return 1
  _lb_orc=0
  _lb_wk_links "$2" "$2" || _lb_orc=1
  [ "$_lb_orc" -ne 0 ] || mkdir -p "$_lb_otree" || _lb_orc=1
  if [ "$_lb_orc" -eq 0 ] && [ "$3" = 1 ]; then _lb_wk_drop "$_lb_otree" "$2" || _lb_orc=1; fi
  [ "$_lb_orc" -ne 0 ] || _lb_wk_merge "$_lb_otree" "$2" || _lb_orc=1
  [ "$_lb_orc" -ne 0 ] || _lb_wk_links "$_lb_otree" "$_lb_otree, once $2 is overlaid," || _lb_orc=1
  rm -f "$_lb_ol"
  return "$_lb_orc"
}

# spec: tests/webkit-overlay-test.sh test_unsupplied_binary_fails_unless_dropped -- a Mach-O a no-macho layer dropped
#       must come from a later layer or be excused by the recipe's drop line for that very path; never silently
#       left out. <recipe> is a file holding lb_wk_recipe's output.
lb_wk_unsupplied() {
  [ $# -eq 2 ] && [ -f "$2" ] || { echo "usage: lb_wk_unsupplied <tree> <recipe-file>" >&2; return 2; }
  _lb_utree="${1%/}"
  [ -f "$_lb_utree.dropped" ] || return 0
  _lb_urc=0
  while IFS= read -r _lb_ue; do
    awk -F '\t' -v p="$_lb_ue" '$1 == "drop" && $2 == p { f = 1 } END { exit !f }' "$2" && continue
    case "$_lb_ue" in */*) _lb_up="${_lb_ue%/*}" ;; *) _lb_up="" ;; esac
    if _lb_wk_inside "$_lb_utree" "$_lb_up" 2>/dev/null; then
      _lb_ud="$_lb_utree/${_lb_rv:+$_lb_rv/}${_lb_ue##*/}"
      if [ -h "$_lb_ud" ] || [ -e "$_lb_ud" ]; then continue; fi
    fi
    echo "longboat: no layer supplies $_lb_ue, a binary a no-macho layer dropped, and the recipe has no drop for it" >&2
    _lb_urc=1
  done < "$_lb_utree.dropped"
  return "$_lb_urc"
}

# spec: tests/webkit-overlay-test.sh test_manifest_round_trips_a_path_with_spaces -- one line per entry of the tree,
#       tab-separated, the path last: d <path>; f <x or -> <sha256> <path>, x for any execute bit; l <target>
#       <path>. Sorted by path, LC_ALL=C, as tests/webkit-pins-test.sh checks a committed one. A path holding a tab,
#       a newline or a backslash (which the hash tools escape), or an entry of another type, is refused.
#       Hashed as shipyard's verified fetch does: shasum -a 256, else coreutils' sha256sum.
lb_wk_manifest() {
  [ $# -eq 1 ] && [ -d "${1:-}" ] || { echo "usage: lb_wk_manifest <tree>" >&2; return 2; }
  if command -v shasum >/dev/null 2>&1; then _lb_mh="shasum -a 256"
  elif command -v sha256sum >/dev/null 2>&1; then _lb_mh=sha256sum
  else echo "longboat: no SHA-256 tool (shasum or sha256sum) to make the manifest with" >&2; return 1
  fi
  _lb_md="$(mktemp -d "${TMPDIR:-/tmp}/longboat-manifest.XXXXXX")" || return 1
  _lb_mrc=0
  (
    cd "$1" || exit 1
    _lb_nl='
'
    _lb_tb="$(printf '\t')"
    _lb_odd="$(find . \( -name "*$_lb_nl*" -o -name "*$_lb_tb*" -o -name '*\\*' \) -print)"
    [ -z "$_lb_odd" ] || { echo "longboat: $1 holds a path with a tab, newline or backslash: $_lb_odd" >&2; exit 1; }
    _lb_odd="$(find . ! -type d ! -type f ! -type l -print)"
    [ -z "$_lb_odd" ] || { echo "longboat: $1 holds an entry that is no file, dir or symlink: $_lb_odd" >&2; exit 1; }
    find . -type d ! -name . | awk '{ sub(/^\.\//, ""); print "d\t" $0 }' > "$_lb_md/d" || exit 1
    _lb_mx='( -perm -100 -o -perm -010 -o -perm -001 )'
    find . -type f $_lb_mx -exec $_lb_mh {} + > "$_lb_md/x" || exit 1
    find . -type f ! $_lb_mx -exec $_lb_mh {} + > "$_lb_md/n" || exit 1
    awk -v t=x '{ p = substr($0, 67); sub(/^\.\//, "", p); print "f\t" t "\t" substr($0, 1, 64) "\t" p }' \
      "$_lb_md/x" > "$_lb_md/f" || exit 1
    awk -v t=- '{ p = substr($0, 67); sub(/^\.\//, "", p); print "f\t" t "\t" substr($0, 1, 64) "\t" p }' \
      "$_lb_md/n" >> "$_lb_md/f" || exit 1
    find . -type l > "$_lb_md/ls" || exit 1
    while IFS= read -r _lb_ml; do
      _lb_mt="$(readlink "$_lb_ml")" || exit 1
      case "$_lb_mt" in
        *"$_lb_tb"*|*"$_lb_nl"*|'') echo "longboat: $1/$_lb_ml is a symlink to an odd target" >&2; exit 1 ;;
      esac
      printf 'l\t%s\t%s\n' "$_lb_mt" "${_lb_ml#./}"
    done < "$_lb_md/ls" > "$_lb_md/l" || exit 1
  ) || _lb_mrc=1
  if [ "$_lb_mrc" -eq 0 ]; then
    cat "$_lb_md/d" "$_lb_md/f" "$_lb_md/l" | awk -F '\t' '{ print $NF "\t" $0 }' \
      | LC_ALL=C sort -t "$(printf '\t')" -k1,1 | cut -f2- > "$_lb_md/all" && cat "$_lb_md/all" || _lb_mrc=1
  fi
  rm -rf "$_lb_md"
  return "$_lb_mrc"
}

# spec: tests/webkit-overlay-test.sh test_check_reports_each_kind_of_difference, test_manifest_ignores_comment_block
#       -- the tree against a committed manifest, its # comment block aside; on a difference, exit 1 naming the first
#       ten differing lines by path, - for what the manifest expects and + for what the tree has
lb_wk_check() {
  [ $# -eq 2 ] && [ -f "${2:-}" ] || { echo "usage: lb_wk_check <tree> <manifest>" >&2; return 2; }
  _lb_cd="$(mktemp -d "${TMPDIR:-/tmp}/longboat-check.XXXXXX")" || return 1
  _lb_crc=0
  lb_wk_manifest "$1" > "$_lb_cd/found" || _lb_crc=1
  if [ "$_lb_crc" -eq 0 ]; then
    awk '!/^#/ && NF' "$2" > "$_lb_cd/expected"
    LC_ALL=C sort "$_lb_cd/expected" > "$_lb_cd/e.sorted"
    LC_ALL=C sort "$_lb_cd/found" > "$_lb_cd/f.sorted"
    { LC_ALL=C comm -23 "$_lb_cd/e.sorted" "$_lb_cd/f.sorted" | awk -F '\t' '{ print $NF "\t0\t-" $0 }'
      LC_ALL=C comm -13 "$_lb_cd/e.sorted" "$_lb_cd/f.sorted" | awk -F '\t' '{ print $NF "\t1\t+" $0 }'
    } | LC_ALL=C sort -t "$(printf '\t')" -k1,1 -k2,2 | cut -f3- > "$_lb_cd/diff"
    if [ -s "$_lb_cd/diff" ]; then
      _lb_cn="$(wc -l < "$_lb_cd/diff" | tr -d ' ')"
      {
        echo "longboat: $1 does not match $2 ($_lb_cn differing lines; - expected, + found):"
        head -n 10 "$_lb_cd/diff"
        [ "$_lb_cn" -le 10 ] || echo "longboat: and $((_lb_cn - 10)) more"
      } >&2
      _lb_crc=1
    fi
  fi
  rm -rf "$_lb_cd"
  return "$_lb_crc"
}
