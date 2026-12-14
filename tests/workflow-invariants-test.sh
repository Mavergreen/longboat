#!/bin/sh
# platform: host-agnostic
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WF="$ROOT/.github/workflows"
REL="$WF/release.yml"
BOT="$WF/shipyard-digest-bot.yml"
REC="$WF/reconcile.yml"
WKR="$WF/webkit-reference.yml"
T="$(mktemp -d "${TMPDIR:-/tmp}/longboat-wf.XXXXXX")"
trap 'rm -rf "$T"' EXIT
fail=0
for f in "$REL" "$BOT" "$REC" "$WKR"; do
  [ -f "$f" ] || { echo "FAIL: no $f" >&2; fail=1; }
done
[ "$fail" -eq 0 ] || exit 1

code() { grep -v '^[[:space:]]*#' "$1" || true; }
job() {
  code "$1" | awk -v j="  $2:" '/^jobs:/ { J = 1; next } /^[^ ]/ { J = 0 } J && $0 == j { p = 1; next }
                                 p && (/^[^ ]/ || /^  [^ ]/) { p = 0 } p'
}

no_pull_request_target() {
  ! code "$1" | grep -q 'pull_request_target' \
    || { echo "pull_request_target would hand a fork PR this repo's secrets" >&2; return 1; }
}

top_level_contents_read() {
  awk '/^permissions:/ { p = 1; next } p && /^[^ ]/ { p = 0 } p' "$1" | grep -qx '  contents: read' \
    || { echo "top-level permissions must be contents: read; only publish writes" >&2; return 1; }
}

publish_writes_contents() {
  job "$1" publish | grep -q 'contents: write' \
    || { echo "publish must declare its own contents: write" >&2; return 1; }
}

every_checkout_drops_credentials() {
  nco="$(code "$1" | grep -c 'uses: actions/checkout@' || true)"
  npc="$(code "$1" | grep -c 'persist-credentials: false' || true)"
  [ "$nco" = "$npc" ] \
    || { echo "every checkout needs persist-credentials: false ($nco checkouts, $npc without credentials)" >&2; return 1; }
}

# spec: shipyard scripts/release-decision.sh -- the one publish decision, on a push and a dispatch alike
ver_step_asks_release_needed_on_push_too() {
  job "$1" version-check > "$T/ver"
  grep -qF '"$SHIPYARD_SCRIPTS/release-decision.sh" --product longboat --repo "$GITHUB_REPOSITORY"' "$T/ver" \
    || { echo "the version-check job must decide by release-decision.sh --product longboat --repo" >&2; return 1; }
  grep -qF 'LOCAL_RELEASE: ${{ inputs.repackage }}' "$T/ver" && grep -qF 'GH_TOKEN: ${{ github.token }}' "$T/ver" \
    || { echo "the version-check job must pass release-decision.sh LOCAL_RELEASE and GH_TOKEN" >&2; return 1; }
  ! grep -qE 'release-needed\.sh|release-state\.sh|REPACKAGE' "$T/ver" \
    || { echo "the version-check job must not re-decide by hand beside release-decision.sh" >&2; return 1; }
  grep -qF 'echo "ver=$ver"; echo "publish=$pub"; echo "mode=$mode"' "$T/ver" \
    || { echo "the version-check job must map version, publish and mode onto ver, publish and mode outputs" >&2; return 1; }
}

# spec: shipyard SKILL.md "Versioning" -- a self-upstream repo's date is the day its own code last changed,
#       derived by release-version.sh from the declared scheme and held to check-release-version.sh, never read
#       from a hand-set UPSTREAM_VERSION
ver_step_derives_the_version() {
  job "$1" version-check > "$T/verd"
  grep -qF 'ver="$(get version)"' "$T/verd" \
    || { echo "the version-check job must take its version from release-decision.sh" >&2; return 1; }
  grep -qF '"$SHIPYARD_SCRIPTS/check-release-version.sh" --product longboat --version "$ver"' "$T/verd" \
    || { echo "the version-check job must hold its version to check-release-version.sh" >&2; return 1; }
  ! grep -q 'UPSTREAM_VERSION' "$T/verd" \
    || { echo "the version-check job must not read UPSTREAM_VERSION for the date: it is derived from our own code" >&2; return 1; }
}

# spec: shipyard's publish-release.yml@v1 -- product is required, and release-mode is the mode version-check derived under
publish_names_product_and_mode() {
  job "$1" publish > "$T/pub"
  grep -qx '      product: longboat' "$T/pub" && grep -qF 'release-mode: "${{ needs.version-check.outputs.mode }}"' "$T/pub" \
    || { echo "the publish job must pass product: longboat and version-check's release-mode" >&2; return 1; }
}

no_tags_trigger() {
  for f in "$@"; do
    if code "$f" | grep -Eq '^[[:space:]]*tags(-ignore)?:'; then
      echo "$(basename "$f") has a tags: trigger; tags are retired as a release input" >&2
      return 1
    fi
  done
}

portable_release_keeps_native_tests() {
  for j in build collect; do
    job "$1" "$j" | grep -qx '    runs-on: ubuntu-latest' \
      || { echo "$j must run on Ubuntu" >&2; return 1; }
  done
  job "$1" native-tests > "$T/native"
  grep -qx '    runs-on: ubuntu-latest' "$T/native" \
    && grep -q 'uses: Mavergreen/mavericks-vm@' "$T/native" \
    && grep -Eq '^    needs: \[(.*, )?build(,|\])' "$T/native" \
    && grep -q 'name: dist-longboat' "$T/native" \
    && grep -q 'run-repo-tests\.sh' "$T/native" \
    || { echo "native-tests must run the suite in a 10.9 guest on Ubuntu against the build's artifact" >&2; return 1; }
  job "$1" publish | grep -Eq '^    needs: \[(.*, )?native-tests(,|\])' \
    || { echo "publishing must wait for native-tests" >&2; return 1; }
}

tests_step_can_extract_the_pin() {
  job "$1" native-tests | awk '/^      - / { s = ($0 == "      - name: Bring shipyard'"'"'s scripts into the workspace") } s' > "$T/bring-step"
  [ -s "$T/bring-step" ] || { echo "the native-tests job has no step that brings shipyard's scripts into the workspace" >&2; return 1; }
  grep -Eq '^          GH_TOKEN: \$\{\{ github\.token \}\}$' "$T/bring-step" \
    && grep -q 'shipyard-scripts\.sh extract' "$T/bring-step" \
    || { echo "the native-tests job must extract the pinned shipyard with GH_TOKEN, so install-test tests install against the scripts Longboat ships" >&2; return 1; }
  job "$1" native-tests | grep -q 'LONGBOAT_SHIPYARD_DIR="\$PWD/\.shipyard-pinned"' \
    || { echo "the guest's tests must use the pinned shipyard (LONGBOAT_SHIPYARD_DIR)" >&2; return 1; }
  job "$1" native-tests | awk '/Bring shipyard/ { exit } /apt-get install -y .*libarchive-tools/ { f = 1 } END { exit !f }' \
    || { echo "the native-tests job must install libarchive-tools before extracting: Ubuntu has no pkgutil" >&2; return 1; }
  job "$1" native-tests | grep -Eq '^          envs: .*\bSHIPYARD_VERSION\b' \
    || { echo "the guest must get SHIPYARD_VERSION: its copied scripts have no install to read the version from" >&2; return 1; }
}

required_check_fails_when_version_check_fails() {
  job "$1" build > "$T/build"
  grep -qx '    if: ${{ !cancelled() }}' "$T/build" \
    || { echo "build is the required check, and GitHub counts a skipped required check as passing: it must run even when version-check fails" >&2; return 1; }
  awk '/^      - / { n++ } n == 1' "$T/build" > "$T/first-step"
  grep -qx '          VER: ${{ needs.version-check.result }}' "$T/first-step" && grep -q '\[ "\$VER" = success \]' "$T/first-step" \
    || { echo "build's first step must fail unless version-check succeeded, so a failed version-check fails the required check" >&2; return 1; }
}

build_checks_the_digest() {
  job "$1" build | grep -Eq '^[[:space:]]*(- )?run: sh build/shipyard-scripts\.sh check[[:space:]]*$' \
    || { echo "the build job must run sh build/shipyard-scripts.sh check, so a stale digest cannot merge" >&2; return 1; }
}

linux_job_runs_repo_tests() {
  job "$1" linux > "$T/linux"
  [ -s "$T/linux" ] || { echo "release.yml has no linux job" >&2; return 1; }
  grep -qx '    runs-on: ubuntu-latest' "$T/linux" \
    || { echo "the linux job must run on ubuntu-latest: it proves the host-agnostic tests and installmedia work off macOS" >&2; return 1; }
  grep -Eq '^[[:space:]]*(- )?run: sh "\$SHIPYARD_SCRIPTS/run-repo-tests\.sh"[[:space:]]*$' "$T/linux" \
    || { echo "the linux job must run sh \"\$SHIPYARD_SCRIPTS/run-repo-tests.sh\", or nothing tests installmedia on Linux" >&2; return 1; }
  job "$1" collect | grep -Eq '^    needs: \[(.*, )?linux(,|\])' \
    || { echo "collect must need the linux job, so a release waits for installmedia's Linux tests" >&2; return 1; }
  ! grep -Eq '^    needs: (build|\[(.*, )?build(,|\]))' "$T/linux" \
    || { echo "the linux job must not need build: a build failure would skip its Linux tests" >&2; return 1; }
}

# platform: the regex reaches awk through ENVIRON, not -v: -v applies string escapes first, so gawk and
#           busybox turn "\$" and "\." into a bare "$" and "." (gawk with a warning on stderr) and the
#           regex no longer means what it says; ENVIRON hands it over byte for byte in every awk
step_of() {
  STEP_RE="$2" awk 'BEGIN { re = ENVIRON["STEP_RE"] } /^      - / { n++ } n && $0 ~ re { print n; f = 1; exit } END { if (!f) print 0 }' "$1"
}

collect_sets_up_readers_before_feeds() {
  job "$1" collect > "$T/collect-order"
  readers="$(step_of "$T/collect-order" 'fetch_clang22\.sh')"
  feeds="$(step_of "$T/collect-order" 'sh .*stand-in-feeds\.sh')"
  [ "$readers" -gt 0 ] && [ "$readers" -lt "$feeds" ] \
    || { echo "stand-in-feeds.sh reads Mach-O, so collect must configure its readers first" >&2; return 1; }
}

build_makes_installmedia_before_package() {
  job "$1" build > "$T/build-order"
  go="$(step_of "$T/build-order" 'sh .*install-products\.sh.*go126-cross@')"
  bd="$(step_of "$T/build-order" 'sh build/build-installmedia\.sh darwin ')"
  bl="$(step_of "$T/build-order" 'sh build/build-installmedia\.sh linux ')"
  ct="$(step_of "$T/build-order" 'sh tests/installmedia-compat-test\.sh')"
  pk="$(step_of "$T/build-order" 'sh build/package\.sh')"
  for s in "go:install-products.sh go126-cross" "bd:build-installmedia.sh darwin" "bl:build-installmedia.sh linux" \
           "ct:installmedia-compat-test.sh" "pk:package.sh"; do
    eval "n=\$${s%%:*}"
    [ "$n" -gt 0 ] || { echo "the build job has no step running ${s#*:}" >&2; return 1; }
  done
  [ "$go" -lt "$bd" ] && [ "$go" -lt "$bl" ] \
    || { echo "Install the pinned Go must come before Build installmedia, which builds with that Go" >&2; return 1; }
  [ "$bd" -lt "$ct" ] \
    || { echo "the installmedia compat step reads the darwin build, so it must follow Build installmedia" >&2; return 1; }
  [ "$ct" -lt "$pk" ] && [ "$bl" -lt "$pk" ] \
    || { echo "Package ships installmedia, so it must follow its build and the compat step" >&2; return 1; }
}

step_text() {
  awk -v n="$2" '/^      - / { i++ } i == n' "$1"
}

uploads_the_tarball() {
  job "$1" "$2" > "$T/up-$2"
  n="$(step_of "$T/up-$2" 'uses: actions/upload-artifact@')"
  [ "$n" -gt 0 ] || { echo "the $2 job uploads no artifact" >&2; return 1; }
  step_text "$T/up-$2" "$n" | grep -qx '            dist/\*\.tar\.gz' \
    || { echo "the $2 job's artifact must carry dist/*.tar.gz, the Linux tarball" >&2; return 1; }
}

build_packs_the_linux_tarball() {
  job "$1" build > "$T/build-linux"
  pk="$(step_of "$T/build-linux" '^[[:space:]]*(- )?run: sh build/package\.sh')"
  pl="$(step_of "$T/build-linux" 'sh build/package-linux\.sh')"
  [ "$pl" -gt 0 ] || { echo "the build job never runs build/package-linux.sh" >&2; return 1; }
  [ "$pk" -gt 0 ] && [ "$pk" -lt "$pl" ] \
    || { echo "package-linux.sh packs package.sh's stage, so it must follow the Package step" >&2; return 1; }
  step_text "$T/build-linux" "$pl" | grep -q 'SOURCE_DATE_EPOCH="$(git log -1 --format=%ct)"' \
    || { echo "package-linux.sh must run with SOURCE_DATE_EPOCH set to HEAD's commit time, or the tarball is not reproducible" >&2; return 1; }
  uploads_the_tarball "$1" build && uploads_the_tarball "$1" collect
}

# spec: docs/DEVELOPING.md "The Linux tarball" -- $1 is the tarball step with its continuation lines joined, its leading
#       blanks and its cat "$x/err" lines dropped; $2 is a command, and $3 the check that must follow it
followed_by() {
  CMD="$2" CHECK="$3" awk 'BEGIN { c = ENVIRON["CMD"]; e = ENVIRON["CHECK"] }
    prev == c && index($0, e) == 1 { ok = 1 } { prev = $0 } END { exit !ok }' "$1"
}

linux_job_smokes_the_tarball() {
  job "$1" linux-tarball > "$T/linux-smoke"
  [ -s "$T/linux-smoke" ] || { echo "release.yml has no linux-tarball job" >&2; return 1; }
  grep -qx '    runs-on: ubuntu-latest' "$T/linux-smoke" \
    || { echo "the linux-tarball job must run on ubuntu-latest: it proves the tarball runs on Linux" >&2; return 1; }
  grep -Eq '^    needs: \[(.*, )?build(,|\])' "$T/linux-smoke" \
    || { echo "the linux-tarball job must need build, whose artifact holds the tarball it runs" >&2; return 1; }
  job "$1" collect | grep -Eq '^    needs: \[(.*, )?linux-tarball(,|\])' \
    || { echo "collect must need the linux-tarball job, so a release waits for the tarball to run on Linux" >&2; return 1; }
  art="$(job "$1" build | sed -n 's/^          name: \(dist-[a-z]*\)$/\1/p' | head -1)"
  dl="$(step_of "$T/linux-smoke" 'uses: actions/download-artifact@')"
  [ "$dl" -gt 0 ] && [ -n "$art" ] && step_text "$T/linux-smoke" "$dl" | grep -q "name: $art[,} ]" \
    || { echo "the linux-tarball job must download the build job's artifact ($art)" >&2; return 1; }
  sm="$(step_of "$T/linux-smoke" 'tar -xzf .*longboat-\$VER-linux-x86_64\.tar\.gz')"
  [ "$sm" -gt "$dl" ] \
    || { echo "the linux-tarball job must extract the tarball after downloading it" >&2; return 1; }
  step_text "$T/linux-smoke" "$sm" | awk '
    { sub(/^[[:space:]]+/, "") }
    $0 == "cat \"$x/err\"" { next }
    buf != "" { $0 = buf " " $0; buf = "" }
    /\\$/ { sub(/[[:space:]]*\\$/, ""); buf = $0; next }
    { print }' > "$T/smoke"
  for want in 'lb="$x/opt/mavergreen/longboat/bin/longboat"' '"$lb" --help'; do
    grep -qxF -- "$want" "$T/smoke" \
      || { echo "the tarball step must run $want" >&2; return 1; }
  done
  followed_by "$T/smoke" 'rc=0; "$lb" media verify 10.6 /dev/null 2>"$x/err" || rc=$?' \
    '[ "$rc" -eq 1 ] && grep -q '"'"'not a disc image'"'"' "$x/err" || {' \
    || { echo "the tarball step must run media verify 10.6 /dev/null and want exit 1 and 'not a disc image'" >&2; return 1; }
  followed_by "$T/smoke" 'rc=0; "$lb" media fetch 10.6 --into "$RUNNER_TEMP/x" || rc=$?' \
    '[ "$rc" -eq 2 ] || {' \
    || { echo "the tarball step must run media fetch 10.6 with no source and want exit 2" >&2; return 1; }
  followed_by "$T/smoke" 'rc=0; "$lb" sdk install 10.9 2>"$x/err" || rc=$?' \
    '[ "$rc" -eq 2 ] && grep -q '"'"'longboat sdk install needs macOS for now'"'"' "$x/err" || {' \
    || { echo "the tarball step must run sdk install 10.9 and want exit 2 and 'longboat sdk install needs macOS for now'" >&2; return 1; }
  # platform: sdk list and sdk fetch were proved on a stock ubuntu:24.04 given curl, xz and perl's shasum, which
  #           ubuntu-latest has, so the smoke holds the tarball to them
  followed_by "$T/smoke" '"$lb" sdk list > "$x/sdks"' \
    'grep -qx "10.9 sdk10-9 available" "$x/sdks" && grep -qx "11.3 sdk11-3 available" "$x/sdks" || {' \
    || { echo "the tarball step must run sdk list and want 10.9 and 11.3 available" >&2; return 1; }
  # spec: shipyard's fetch_sdk.sh (v1.0.545) -- the opted-in 10.9 SDK is a sibling carrying SDKSettings.json
  followed_by "$T/smoke" 'sdk="$("$lb" sdk fetch 10.9 --into "$RUNNER_TEMP/sdk")"' \
    'want="$RUNNER_TEMP/sdk/with-sdk-settings-json/MacOSX10.9.sdk"' \
    || { echo "the tarball step must run sdk fetch 10.9 and want the opted-in SDK's path" >&2; return 1; }
  followed_by "$T/smoke" 'want="$RUNNER_TEMP/sdk/with-sdk-settings-json/MacOSX10.9.sdk"' \
    '[ "$sdk" = "$want" ] && [ -f "$sdk/SDKSettings.plist" ] && [ -f "$sdk/SDKSettings.json" ] || {' \
    || { echo "the tarball step must want the SDK it prints, holding SDKSettings.plist and SDKSettings.json" >&2; return 1; }
}

reconcile_dispatches_a_declared_input() {
  key="$(code "$1" | sed -n 's/^[[:space:]]*dispatch-field:[[:space:]]*\([A-Za-z_-]*\)=.*/\1/p')"
  [ -n "$key" ] || key=local_release
  awk '/^  workflow_dispatch:/ { d = 1; next }
       d && /^    inputs:/ { i = 1; next }
       i && /^      [^ ]/ { s = $0; sub(/^ */, "", s); sub(/:.*/, "", s); print s; next }
       i && /^        / { next }
       /^ *$/ { next }
       { d = 0; i = 0 }' "$2" \
    | grep -qx "$key" \
    || { echo "reconcile dispatches -f $key=..., which release.yml does not declare as a workflow_dispatch input" >&2; return 1; }
}

bot_digest_job_reads_only() {
  grep -qx 'permissions: {}' "$1" || { echo "the bot's top-level permissions must be {}" >&2; return 1; }
  perms="$(job "$1" digest | awk '/^    permissions:/ { p = 1; print; next } p && /^      [^ ]/ { print; next } { p = 0 }')"
  [ "$perms" = "$(printf '    permissions:\n      contents: read')" ] \
    || { echo "the digest job reads shipyard's bytes, so it holds contents: read and nothing else; got: $perms" >&2; return 1; }
  job "$1" digest | grep -q 'persist-credentials: false' \
    || { echo "the digest job's checkout must not persist its token" >&2; return 1; }
}

bot_push_job_pushes_as_the_app() {
  job "$1" push > "$T/push"
  grep -qx '    needs: digest' "$T/push" \
    || { echo "the push job must run only after the digest job" >&2; return 1; }
  grep -q 'uses: actions/create-github-app-token@' "$T/push" \
    && grep -qx '          client-id: ${{ vars.PINS_BOT_CLIENT_ID }}' "$T/push" \
    && grep -qx '          private-key: ${{ secrets.PINS_BOT_PRIVATE_KEY }}' "$T/push" \
    && grep -qx '          permission-contents: write' "$T/push" \
    || { echo "the push job must mint the pins-bot App's token: a GITHUB_TOKEN push starts no check that counts for the PR" >&2; return 1; }
  grep -qx '          token: ${{ steps.app-token.outputs.token }}' "$T/push" \
    || { echo "the push job's checkout must push with the App's token" >&2; return 1; }
  ! grep -Eq '^      (contents|actions): write$' "$T/push" \
    || { echo "the push job's GITHUB_TOKEN writes nothing: the App's token does the pushing" >&2; return 1; }
  ! grep -q 'gh workflow run' "$T/push" \
    || { echo "a dispatched build does not count for the PR's required check; the App's push starts the real one" >&2; return 1; }
}

# platform: the App's push starts a bot run of its own; in the push run's concurrency group it would
#           cancel that run just after its push, and it has nothing to check (its push is the digest)
bot_skips_its_own_push() {
  grep -Fqx "  group: shipyard-digest-bot-\${{ github.ref }}\${{ github.actor == 'mavergreen-pins-bot[bot]' && format('-{0}', github.run_id) || '' }}" "$1" \
    || { echo "the run the App's push starts needs a concurrency group of its own, or it cancels the run that pushed" >&2; return 1; }
  job "$1" digest | grep -qx "    if: github.actor != 'mavergreen-pins-bot\[bot\]'" \
    || { echo "the digest job must skip the run the App's own push starts" >&2; return 1; }
}

# spec: INGREDIENTS.md "The shipyard scripts digest" -- fill only downloads, unpacks and hashes shipyard's
#       pkg, so it runs on Linux and spends none of the org's macOS runners; bsdtar unpacks the pkg there
bot_digest_job_runs_on_linux() {
  job "$1" digest > "$T/digest"
  grep -qx '    runs-on: ubuntu-latest' "$T/digest" \
    || { echo "the digest job must run on ubuntu-latest: it needs no macOS, and macOS runners are scarce" >&2; return 1; }
  awk '/libarchive-tools/ { a = NR } /digest-bot\.sh fill/ { f = NR } END { exit !(a && f && a < f) }' "$T/digest" \
    || { echo "the digest job must install libarchive-tools (bsdtar) before digest-bot.sh fill unpacks the pkg" >&2; return 1; }
}

# spec: shipyard check 29 -- the run's own pkg is installed and run on Mac OS X 10.9 before publish;
#       the guest runs on a Linux runner, so it spends none of the org's macOS runners
vm_test_installs_the_runs_pkg_on_10_9() {
  job "$1" vm-test > "$T/vm"
  [ -s "$T/vm" ] || { echo "release.yml has no vm-test job" >&2; return 1; }
  grep -qx '    runs-on: ubuntu-latest' "$T/vm" \
    || { echo "the vm-test job must run on ubuntu-latest: mavericks-vm boots its guest under KVM there" >&2; return 1; }
  grep -Eqx '    needs: \[.*build.*\]' "$T/vm" && grep -Eqx '    needs: \[.*version-check.*\]' "$T/vm" \
    || { echo "the vm-test job must need build (its pkg) and version-check (its version)" >&2; return 1; }
  grep -q 'name: dist-longboat' "$T/vm" \
    || { echo "the vm-test job must download the build's dist-longboat artifact, this run's own pkg" >&2; return 1; }
  grep -q 'uses: Mavergreen/mavericks-vm@v1' "$T/vm" \
    && grep -qx '          image-key: ${{ secrets.MAVERICKS_VM_KEY }}' "$T/vm" \
    || { echo "the vm-test job must run its guest with Mavergreen/mavericks-vm@v1 and MAVERICKS_VM_KEY" >&2; return 1; }
  grep -q 'run: sh build/vm-acceptance.sh "dist/longboat-\$LONGBOAT_VERSION_UNDER_TEST.pkg" "\$LONGBOAT_VERSION_UNDER_TEST"' "$T/vm" \
    || { echo "the guest must run build/vm-acceptance.sh on this run's pkg and version" >&2; return 1; }
}

publish_needs_vm_test() {
  job "$1" publish | grep -Eqx '    needs: \[(.*, )?vm-test(, .*)?\]' \
    || { echo "publish must need vm-test, or a pkg that fails on 10.9 publishes" >&2; return 1; }
}

no_expressions_in_run_blocks() {
  awk '{ match($0, /^ */); ind = RLENGTH }
       inrun && (ind > runind || $0 ~ /^ *$/) { if (index($0, "${{")) { print NR ": " $0; bad = 1 } next }
       { inrun = 0 }
       /^ *- run: *[|>]/ { inrun = 1; runind = ind + 2; next }
       /^ *run: *[|>]/ { inrun = 1; runind = ind; next }
       /^ *(- )?run: / { if (index($0, "${{")) { print NR ": " $0; bad = 1 } }
       END { exit bad }' "$1" >&2 \
    || { echo "a run: block interpolates \${{ }}; pass values through env:" >&2; return 1; }
}

# spec: .github/workflows/webkit-reference.yml -- run by hand or by a push to its own branch only, in CI's clean 10.9 guest, and nothing but the
#       listing of paths and hashes is uploaded: no Apple file leaves the guest
webkit_reference_uploads_only_the_listing() {
  [ "$(code "$1" | awk '/^on:/ { p = 1; next } p && /^[^ ]/ { p = 0 } p && NF')" = "$(printf '%s\n' '  workflow_dispatch:' \
    '  push:' '    branches: [webkit-reference]')" ] \
    || { echo "webkit-reference.yml must run on workflow_dispatch and a push to webkit-reference alone" >&2; return 1; }
  grep -q 'uses: Mavergreen/mavericks-vm@v1' "$1" \
    && grep -qx '          image-key: ${{ secrets.MAVERICKS_VM_KEY }}' "$1" \
    || { echo "webkit-reference.yml must list the clean guest with mavericks-vm and MAVERICKS_VM_KEY" >&2; return 1; }
  grep -q 'sh build/webkit-reference.sh list webkit9537-78-2 /' "$1" \
    || { echo "the guest must run build/webkit-reference.sh list over its own root" >&2; return 1; }
  [ "$(code "$1" | grep -c 'uses: actions/upload-artifact@')" -eq 1 ] \
    && code "$1" | grep -Eqx '          path: webkit-reference-10\.9\.tsv' \
    || { echo "webkit-reference.yml must upload one artifact, the listing alone" >&2; return 1; }
  grep -qF '$1 == "f" && NF == 4 && ($2 == "-" || $2 == "x") && length($3) == 64 && $3 !~ /[^0-9a-f]/ { next }' "$1" \
    || { echo "webkit-reference.yml must accept an f line only with mode - or x and a 64-hex sha256" >&2; return 1; }
}

expect() {
  if "$@" 2>"$T/err"; then echo "ok: $1"; else echo "FAIL: $1: $(cat "$T/err")" >&2; fail=1; fi
}

refuses() {
  mutant=$1; shift
  if "$@" 2>/dev/null; then
    echo "FAIL: $1 accepted a workflow mutated to break it ($mutant)" >&2; fail=1
  else
    echo "ok: $1 refuses $mutant"
  fi
}

expect_on_mutant() {
  what=$1; shift
  if "$@" 2>"$T/err"; then echo "ok: $1 accepts $what"; else echo "FAIL: $1 refused $what: $(cat "$T/err")" >&2; fail=1; fi
}

move_step() {
  awk -v mv="      - name: $1" -v at="      - name: $2" '
    /^      - / || /^  [^ ]/ { inmv = ($0 == mv) }
    inmv { buf = buf $0 "\n"; next }
    { line[++n] = $0 }
    END { for (i = 1; i <= n; i++) { if (line[i] == at) printf "%s", buf; print line[i] } }'
}

mutant() {
  m="$T/$1.yml"; src=$2; shift 2
  "$@" < "$src" > "$m"
  if cmp -s "$src" "$m"; then echo "FAIL: mutant $m is unchanged; the mutation no longer applies" >&2; fail=1; fi
}

expect no_pull_request_target "$REL"
expect top_level_contents_read "$REL"
expect publish_writes_contents "$REL"
expect vm_test_installs_the_runs_pkg_on_10_9 "$REL"
expect publish_needs_vm_test "$REL"
expect every_checkout_drops_credentials "$REL"
expect ver_step_asks_release_needed_on_push_too "$REL"
expect ver_step_derives_the_version "$REL"
expect publish_names_product_and_mode "$REL"
expect no_tags_trigger "$WF"/*.yml
expect build_checks_the_digest "$REL"
expect required_check_fails_when_version_check_fails "$REL"
expect portable_release_keeps_native_tests "$REL"
expect tests_step_can_extract_the_pin "$REL"
expect linux_job_runs_repo_tests "$REL"
expect collect_sets_up_readers_before_feeds "$REL"
expect build_makes_installmedia_before_package "$REL"
expect build_packs_the_linux_tarball "$REL"
expect linux_job_smokes_the_tarball "$REL"
expect reconcile_dispatches_a_declared_input "$REC" "$REL"
expect bot_digest_job_reads_only "$BOT"
expect bot_push_job_pushes_as_the_app "$BOT"
expect bot_skips_its_own_push "$BOT"
expect bot_digest_job_runs_on_linux "$BOT"
expect no_expressions_in_run_blocks "$BOT"
expect no_pull_request_target "$WKR"
expect top_level_contents_read "$WKR"
expect every_checkout_drops_credentials "$WKR"
expect no_expressions_in_run_blocks "$WKR"
expect webkit_reference_uploads_only_the_listing "$WKR"

mutant no-release-decision "$REL" sed 's/release-decision\.sh/release-undecided.sh/'
refuses "a ver step without release-decision.sh" ver_step_asks_release_needed_on_push_too "$m"
mutant no-local-release "$REL" sed '/LOCAL_RELEASE: /d'
refuses "a ver step without LOCAL_RELEASE" ver_step_asks_release_needed_on_push_too "$m"
mutant hand-date "$REL" sed 's|ver="$(get version)"|ver="$(tr -d "[:space:]" < UPSTREAM_VERSION).1"|'
refuses "a ver step that reads the date from UPSTREAM_VERSION" ver_step_derives_the_version "$m"
mutant no-version-check "$REL" sed '/check-release-version\.sh/d'
refuses "a ver step without check-release-version.sh" ver_step_derives_the_version "$m"
mutant publish-no-product "$REL" sed '/^      product: longboat$/d'
refuses "a publish job without its product" publish_names_product_and_mode "$m"
mutant tags "$REL" awk '{ print } /^  push:$/ { print "    tags: [\"*\"]" }'
refuses "a tags: trigger" no_tags_trigger "$m"
mutant no-digest-check "$REL" sed '/shipyard-scripts\.sh check/d'
refuses "a build without the digest check" build_checks_the_digest "$m"
mutant untested-native "$REL" sed 's/scan, vm-test, native-tests/scan, vm-test/'
refuses "a publish that does not wait for native-tests" portable_release_keeps_native_tests "$m"
mutant tests-no-token "$REL" awk '/^      - / { s = ($0 == "      - name: Bring shipyard'"'"'s scripts into the workspace") } !(s && (/GH_TOKEN/ || /^        env:$/)) { print }'
refuses "an extract step without GH_TOKEN" tests_step_can_extract_the_pin "$m"
mutant tests-no-pin "$REL" sed 's/LONGBOAT_SHIPYARD_DIR="\$PWD\/\.shipyard-pinned" //'
refuses "guest tests without the pinned shipyard" tests_step_can_extract_the_pin "$m"
mutant tests-no-xar "$REL" awk '/^  native-tests:$/ { n = 1 } /^  [a-z]/ && !/^  native-tests:$/ { n = 0 } !(n && /apt-get install -y libarchive-tools/) { print }'
refuses "an extract on Ubuntu without bsdtar" tests_step_can_extract_the_pin "$m"
mutant guest-no-shipyard-version "$REL" sed 's/^\(          envs: .*\) SHIPYARD_VERSION/\1/'
refuses "a guest without SHIPYARD_VERSION" tests_step_can_extract_the_pin "$m"
mutant native-on-macos "$REL" awk '/^  native-tests:$/ { v = 1 } v && $0 == "    runs-on: ubuntu-latest" { print "    runs-on: macos-26"; v = 0; next } { print }'
refuses "native-tests back on a macOS runner" portable_release_keeps_native_tests "$m"
mutant default-dispatch "$REC" sed '/dispatch-field/d'
refuses "reconcile's default local_release=true dispatch" reconcile_dispatches_a_declared_input "$m" "$REL"
mutant digest-writes "$BOT" sed 's/^      contents: read$/      contents: write/'
refuses "a digest job with contents: write" bot_digest_job_reads_only "$m"
mutant digest-actions "$BOT" awk '{ print } /^      contents: read$/ { print "      actions: write" }'
refuses "a digest job with a second permission" bot_digest_job_reads_only "$m"
mutant digest-persists "$BOT" sed '/persist-credentials: false/d'
refuses "a digest job whose checkout keeps its token" bot_digest_job_reads_only "$m"
mutant push-alone "$BOT" sed '/^    needs: digest$/d'
refuses "a push job that does not wait for the digest job" bot_push_job_pushes_as_the_app "$m"
mutant push-github-token "$BOT" sed 's/steps\.app-token\.outputs\.token/github.token/'
refuses "a push job whose checkout pushes with GITHUB_TOKEN" bot_push_job_pushes_as_the_app "$m"
mutant push-dispatch "$BOT" awk '{ print } /git push origin/ { print "          gh workflow run release.yml --ref \"$BRANCH\"" }'
refuses "a push job that dispatches release.yml" bot_push_job_pushes_as_the_app "$m"
mutant push-writes "$BOT" awk '{ print } /^    needs: digest$/ { print "    permissions:"; print "      contents: write" }'
refuses "a push job whose GITHUB_TOKEN can write" bot_push_job_pushes_as_the_app "$m"
mutant own-group "$BOT" sed "s/\\\${{ github.actor == 'mavergreen-pins-bot\\[bot\\]' && format('-{0}', github.run_id) || '' }}\$//"
refuses "a bot whose own push shares the group that cancels" bot_skips_its_own_push "$m"
mutant own-run "$BOT" sed "/^    if: github.actor != 'mavergreen-pins-bot\\[bot\\]'\$/d"
refuses "a digest job that runs on the App's own push" bot_skips_its_own_push "$m"
mutant digest-on-macos "$BOT" awk '!d && $0 == "    runs-on: ubuntu-latest" { print "    runs-on: macos-26"; d = 1; next } { print }'
refuses "a digest job on a macOS runner" bot_digest_job_runs_on_linux "$m"
mutant digest-no-bsdtar "$BOT" sed '/libarchive-tools/d'
refuses "a digest job that unpacks the pkg without installing bsdtar" bot_digest_job_runs_on_linux "$m"
mutant publish-no-vm "$REL" sed 's/^    needs: \[version-check, collect, scan, vm-test, native-tests\]$/    needs: [version-check, collect, scan, native-tests]/'
refuses "a publish that does not wait for vm-test" publish_needs_vm_test "$m"
mutant vm-on-macos "$REL" awk '/^  vm-test:$/ { v = 1 } v && $0 == "    runs-on: ubuntu-latest" { print "    runs-on: macos-26"; v = 0; next } { print }'
refuses "a vm-test job on a macOS runner" vm_test_installs_the_runs_pkg_on_10_9 "$m"
mutant vm-no-acceptance "$REL" sed 's|run: sh build/vm-acceptance.sh|run: sw_vers; sh build/vm-acceptance.sh-not|'
refuses "a guest that never runs the acceptance script" vm_test_installs_the_runs_pkg_on_10_9 "$m"
mutant vm-no-pkg "$REL" sed '/^  vm-test:$/,/^  [a-z]/ s/name: dist-longboat/name: some-other-artifact/'
refuses "a vm-test job that tests some other artifact" vm_test_installs_the_runs_pkg_on_10_9 "$m"
mutant build-skips "$REL" sed '/^    if: \${{ !cancelled() }}$/d'
refuses "a required build that is skipped when version-check fails" required_check_fails_when_version_check_fails "$m"
mutant build-no-guard "$REL" sed 's/needs\.version-check\.result/needs.version-check.outputs.version/'
refuses "a required build that runs on whatever version-check left" required_check_fails_when_version_check_fails "$m"
mutant run-expr "$BOT" sed 's|refs/heads/\$BRANCH|refs/heads/${{ github.ref_name }}|'
refuses "a run: block that interpolates \${{ }}" no_expressions_in_run_blocks "$m"
mutant linux-no-tests "$REL" awk '/^  [^ ]/ { j = $0 } !(j == "  linux:" && /run-repo-tests\.sh/) { print }'
refuses "a linux job that does not run the repo's tests" linux_job_runs_repo_tests "$m"
mutant collect-skips-linux "$REL" sed 's/^    needs: \[version-check, build, linux, linux-tarball, native-tests\]$/    needs: [version-check, build, linux-tarball]/'
refuses "a collect that does not wait for the linux job" linux_job_runs_repo_tests "$m"
mutant collect-linux-first "$REL" sed 's/^    needs: \[version-check, build, linux, linux-tarball, native-tests\]$/    needs: [linux, version-check, build, linux-tarball]/'
expect_on_mutant "collect needing linux first" linux_job_runs_repo_tests "$m"
mutant collect-linux-only "$REL" sed 's/^    needs: \[version-check, build, linux, linux-tarball, native-tests\]$/    needs: [linux, linux-tarball]/'
expect_on_mutant "collect needing only linux" linux_job_runs_repo_tests "$m"
mutant collect-linuxish "$REL" sed 's/^    needs: \[version-check, build, linux, linux-tarball, native-tests\]$/    needs: [version-check, build, linux-arm, linux-tarball]/'
refuses "a collect that needs only a job named like linux" linux_job_runs_repo_tests "$m"
mutant linux-macos "$REL" awk '/^  [^ ]/ { j = $0 } { if (j == "  linux:") sub(/ubuntu-latest/, "macos-26"); print }'
refuses "a linux job that runs on macOS" linux_job_runs_repo_tests "$m"
mutant linux-checkout-creds "$REL" awk '/^  [^ ]/ { j = $0 } { if (j == "  linux:") sub(/persist-credentials: false/, "persist-credentials: true"); print }'
refuses "a linux checkout that keeps its token" every_checkout_drops_credentials "$m"
mutant checkout-creds "$REL" awk '!d && sub(/persist-credentials: false/, "persist-credentials: true") { d = 1 } { print }'
refuses "a release checkout that keeps its token" every_checkout_drops_credentials "$m"
mutant package-first "$REL" move_step Package "Install the pinned Go"
refuses "a Package step before installmedia is built" build_makes_installmedia_before_package "$m"
mutant go-late "$REL" move_step "Install the pinned Go" Package
refuses "a pinned Go installed after Build installmedia" build_makes_installmedia_before_package "$m"
mutant compat-first "$REL" move_step "installmedia imports nothing 10.9 lacks" "Build installmedia"
refuses "a compat step before the build it reads" build_makes_installmedia_before_package "$m"
mutant compat-late "$REL" move_step "installmedia imports nothing 10.9 lacks" Tests
refuses "a compat step after Package" build_makes_installmedia_before_package "$m"
mutant no-compat "$REL" sed '/installmedia-compat-test\.sh/d'
refuses "a build job without the compat step" build_makes_installmedia_before_package "$m"
mutant no-linux-build "$REL" sed '/build-installmedia\.sh linux/d'
refuses "a build job that builds no linux installmedia" build_makes_installmedia_before_package "$m"
mutant no-package-linux "$REL" sed '/package-linux\.sh/d'
refuses "a build that never packs the Linux tarball" build_packs_the_linux_tarball "$m"
mutant package-linux-first "$REL" move_step "Package for Linux" Package
refuses "a Linux tarball packed before Package stages it" build_packs_the_linux_tarball "$m"
mutant no-epoch "$REL" sed 's/SOURCE_DATE_EPOCH="\$(git log -1 --format=%ct)"/SOURCE_DATE_EPOCH="$(date +%s)"/'
refuses "a Linux tarball stamped with the time of the build" build_packs_the_linux_tarball "$m"
mutant build-artifact-no-tarball "$REL" awk '/^  [^ ]/ { j = $0 } !(j == "  build:" && /dist\/\*\.tar\.gz/) { print }'
refuses "a build artifact without the tarball" build_packs_the_linux_tarball "$m"
mutant collect-artifact-no-tarball "$REL" awk '/^  [^ ]/ { j = $0 } !(j == "  collect:" && /dist\/\*\.tar\.gz/) { print }'
refuses "a release artifact without the tarball" build_packs_the_linux_tarball "$m"
mutant tarball-before-build "$REL" sed 's/^    needs: \[version-check, build\]$/    needs: version-check/'
refuses "a linux-tarball job that does not wait for the build's tarball" linux_job_smokes_the_tarball "$m"
mutant linux-needs-build "$REL" awk '/^  [^ ]/ { j = $0 } { if (j == "  linux:") sub(/^    needs: version-check$/, "    needs: [version-check, build]"); print }'
refuses "a linux job that waits for the build" linux_job_runs_repo_tests "$m"
mutant collect-skips-tarball "$REL" sed 's/^    needs: \[version-check, build, linux, linux-tarball, native-tests\]$/    needs: [version-check, build, linux]/'
refuses "a collect that does not wait for the linux-tarball job" linux_job_smokes_the_tarball "$m"
mutant tarball-no-download "$REL" awk '/^  [^ ]/ { j = $0 } !(j == "  linux-tarball:" && /download-artifact/) { print }'
refuses "a linux-tarball job that downloads no artifact" linux_job_smokes_the_tarball "$m"
mutant tarball-other-artifact "$REL" awk '/^  [^ ]/ { j = $0 } { if (j == "  linux-tarball:") sub(/name: dist-longboat/, "name: dist-other"); print }'
refuses "a linux-tarball job that downloads another artifact" linux_job_smokes_the_tarball "$m"
mutant verify-wants-0 "$REL" sed 's/-eq 1 \] && grep -q .not a disc image./-eq 0 ] \&\& grep -q "not a disc image"/'
refuses "a verify that wants exit 0" linux_job_smokes_the_tarball "$m"
mutant fetch-wants-0 "$REL" sed 's/\[ "\$rc" -eq 2 \] || { echo "::error::media fetch/[ "$rc" -eq 0 ] || { echo "::error::media fetch/'
refuses "a fetch with no source that wants exit 0" linux_job_smokes_the_tarball "$m"
mutant install-wants-0 "$REL" sed 's/-eq 2 \] && grep -q .longboat sdk install needs macOS for now./-eq 0 ] \&\& grep -q "longboat sdk install needs macOS for now"/'
refuses "an install that wants exit 0" linux_job_smokes_the_tarball "$m"
mutant no-install "$REL" sed '/"\$lb" sdk install 10\.9/d'
refuses "a tarball step that never runs install" linux_job_smokes_the_tarball "$m"
mutant smoke-first "$REL" move_step "The Linux tarball runs here" "Download the build's artifact"
refuses "a tarball step before the download" linux_job_smokes_the_tarball "$m"
mutant smoke-no-verify "$REL" sed '/media verify 10\.6 \/dev\/null/d'
refuses "a tarball step that never verifies" linux_job_smokes_the_tarball "$m"
mutant smoke-no-fetch "$REL" sed '/media fetch 10\.6 --into/d'
refuses "a tarball step that never fetches" linux_job_smokes_the_tarball "$m"
mutant smoke-no-sdk-list "$REL" sed '/"\$lb" sdk list/d'
refuses "a tarball step that never lists the SDKs" linux_job_smokes_the_tarball "$m"
mutant smoke-no-sdk-fetch "$REL" sed '/"\$lb" sdk fetch 10\.9/d'
refuses "a tarball step that never fetches an SDK" linux_job_smokes_the_tarball "$m"
mutant smoke-no-help "$REL" sed '/"\$lb" --help/d'
refuses "a tarball step that never runs --help" linux_job_smokes_the_tarball "$m"
mutant wkr-push "$WKR" sed 's/^    branches: \[webkit-reference\]$/    branches: [main]/'
refuses "a webkit-reference that runs on a push to main" webkit_reference_uploads_only_the_listing "$m"
mutant wkr-pr "$WKR" awk '{ print } $0 == "  workflow_dispatch:" { print "  pull_request:" }'
refuses "a webkit-reference that runs on pull requests" webkit_reference_uploads_only_the_listing "$m"
mutant wkr-upload-all "$WKR" sed 's/^          path: webkit-reference-10\.9\.tsv$/          path: ./'
refuses "a webkit-reference that uploads the workspace" webkit_reference_uploads_only_the_listing "$m"
mutant wkr-any-hash "$WKR" sed 's/ length(\$3) == 64 \&\&//'
refuses "a webkit-reference that accepts a hash of any length" webkit_reference_uploads_only_the_listing "$m"
exit "$fail"
