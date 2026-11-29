name: release

on:
  push:
    branches: [main]
  pull_request:
    branches: [main]
  workflow_dispatch:
    inputs:
      repackage:
        description: "Publish a packaging-only .N+1 even though this declared state is released"
        type: boolean
        default: false
      reconcile:
        description: "Set by the nightly reconcile backstop"
        type: boolean
        default: false

permissions:
  contents: read

# spec: shipyard SKILL.md "Release workflow" -- a run that can publish is alone in its group
concurrency:
  group: >-
    release-${{ github.event_name == 'pull_request' && github.ref || github.run_id }}
  cancel-in-progress: ${{ github.event_name == 'pull_request' }}

jobs:
  version-check:
    runs-on: ubuntu-latest
    outputs:
      version: ${{ steps.ver.outputs.ver }}
      publish: ${{ steps.ver.outputs.publish }}
      mode: ${{ steps.ver.outputs.mode }}
    steps:
      - uses: actions/checkout@v7
        with: { fetch-depth: 0, persist-credentials: false }
      - uses: Mavergreen/shipyard/.github/actions/install@v1
      # spec: INGREDIENTS.md "Declared state" -- the shipyard scripts digest is declared state, so a push
      #       to main publishes exactly when release-needed.sh finds no release carrying it; shipyard SKILL.md
      #       "Versioning" -- the date is the day our own code last changed, derived, so whatever cuts the next
      #       release names it right; INGREDIENTS.md "## Versioning" declares self-upstream-date, so
      #       release-version.sh derives it and check-release-version.sh refuses a mismatch, or a publishing
      #       run without its notes, before anything builds
      - name: Version (YYYYMMDD.N) + publish decision
        id: ver
        env:
          REPACKAGE: ${{ inputs.repackage }}
          LOCAL_RELEASE: ${{ inputs.repackage }}
          GH_TOKEN: ${{ github.token }}
        run: |
          set -eu
          mode="$(sh "$SHIPYARD_SCRIPTS/release-mode.sh")"
          ver="$(sh "$SHIPYARD_SCRIPTS/release-version.sh" --product longboat --mode "$mode")"
          pub=no
          if [ "$GITHUB_REF" = refs/heads/main ]; then
            if [ "$GITHUB_EVENT_NAME" = workflow_dispatch ] || [ "$GITHUB_EVENT_NAME" = push ]; then
              if [ "$REPACKAGE" = true ]; then
                pub=yes
              else
                digest="$(sh "$SHIPYARD_SCRIPTS/release-state.sh")"
                answer="$(sh "$SHIPYARD_SCRIPTS/release-needed.sh" --digest "$digest" --version "$ver")"
                echo "release-needed: $answer"
                if [ "$answer" = PUBLISH ]; then pub=yes; fi
              fi
            fi
          fi
          sh "$SHIPYARD_SCRIPTS/check-release-version.sh" --product longboat --version "$ver" --sha "$GITHUB_SHA" \
            --mode "$mode" --publishing "$pub"
          printf '%s\n' "$ver" > VERSION
          { echo "ver=$ver"; echo "publish=$pub"; echo "mode=$mode"; } >> "$GITHUB_OUTPUT"
          echo "version=$ver publish=$pub mode=$mode"

  # platform: build is the PR's required check, and GitHub counts a SKIPPED required check as passing
  #           (swift's PR 9 merged that way), so build runs even when version-check fails, and then fails first
  build:
    needs: version-check
    if: ${{ !cancelled() }}
    runs-on: macos-26
    timeout-minutes: 60
    steps:
      - name: The version-check job succeeded
        env:
          VER: ${{ needs.version-check.result }}
        run: '[ "$VER" = success ] || { echo "::error::version-check ended $VER, so this build has no version to build"; exit 1; }'
      - uses: actions/checkout@v7
        with: { fetch-depth: 0, persist-credentials: false }
      - uses: Mavergreen/shipyard/.github/actions/install@v1
      - name: Build out of tree
        run: echo "MAVERICKS_BUILD_ROOT=$RUNNER_TEMP/mm-build" >> "$GITHUB_ENV"
      - name: Pin the version the version-check job resolved
        run: printf '%s\n' "${{ needs.version-check.outputs.version }}" > VERSION
      - name: Record the pre-build tree
        run: sh "$SHIPYARD_SCRIPTS/assert-tree-clean.sh" --record
      - name: The committed shipyard scripts digest is the pinned shipyard's
        env:
          GH_TOKEN: ${{ github.token }}
        run: sh build/shipyard-scripts.sh check
      - name: Build the universal updater
        run: sh build/build-updater.sh
      - name: Install the pinned Go
        run: |
          set -eu
          bin="$(sh build/install-go.sh "$(tr -d '[:space:]' < components/golang/version)")"
          printf '%s\n' "$bin" >> "$GITHUB_PATH"
      - name: Build installmedia
        run: |
          set -eu
          sh build/build-installmedia.sh darwin "$MAVERICKS_BUILD_ROOT/installmedia/darwin-x86_64/installmedia"
          sh build/build-installmedia.sh linux "$MAVERICKS_BUILD_ROOT/installmedia/linux-x86_64/installmedia"
      - name: installmedia imports nothing 10.9 lacks
        run: sh tests/installmedia-compat-test.sh
      - name: Package
        env:
          GH_TOKEN: ${{ github.token }}
        run: sh build/package.sh
      # spec: docs/DEVELOPING.md "The Linux tarball" -- every entry's mtime is HEAD's commit time, so with the family's pinned
      #       Go (components/golang/version) a commit packs to the same tarball wherever and whenever it is built
      - name: Package for Linux
        run: |
          set -eu
          SOURCE_DATE_EPOCH="$(git log -1 --format=%ct)"
          export SOURCE_DATE_EPOCH
          sh build/package-linux.sh
      - name: Tests
        env:
          GH_TOKEN: ${{ github.token }}
        run: sh "$SHIPYARD_SCRIPTS/run-repo-tests.sh"
      - uses: actions/upload-artifact@v7
        with:
          name: dist-longboat
          path: |
            dist/*.pkg
            dist/*.tar.gz
            dist/build-info.txt
      - name: The build must not have written into the source tree
        run: sh "$SHIPYARD_SCRIPTS/assert-tree-clean.sh"

  linux:
    needs: version-check
    runs-on: ubuntu-latest
    timeout-minutes: 30
    steps:
      - uses: actions/checkout@v7
        with: { persist-credentials: false }
      - uses: Mavergreen/shipyard/.github/actions/install@v1
      - uses: actions/setup-go@v7
        with: { go-version-file: installmedia/go.mod, cache-dependency-path: installmedia/go.mod }
      # platform: Ubuntu's 7zip package is 7-Zip itself (23.01 on 24.04); p7zip-full is now only a
      #           transitional name for it, so ask for the real one
      # spec: tests/webkit-layer-test.sh -- webkit fetch opens Apple's pkgs with bsdtar on Linux, and the test
      #       builds its xar fixtures with it; bzip2 compresses the combo-shaped Payload fixture
      - name: Install the HFS+ and disc image tools
        run: |
          set -eu
          sudo apt-get update
          sudo apt-get install -y hfsprogs 7zip dmg2img libarchive-tools bzip2
      - name: Tests
        env:
          LONGBOAT_GO_RACE: "1"
          LONGBOAT_REQUIRE_HFS_TOOLS: "1"
          GOTOOLCHAIN: local
        run: sh "$SHIPYARD_SCRIPTS/run-repo-tests.sh"
      # spec: packer-plugin-macosx .github/workflows/ci.yml (its cross-build step) and its docs/decisions/0005
      #       -- the plugin imports installmedia and cross-builds for these six targets
      - name: Cross-build installmedia for the plugin's targets
        working-directory: installmedia
        env:
          GOTOOLCHAIN: local
          CGO_ENABLED: "0"
        run: |
          set -eu
          for t in linux/amd64 linux/arm64 darwin/amd64 darwin/arm64 netbsd/amd64 netbsd/arm64; do
            echo "go build $t"
            GOOS="${t%/*}" GOARCH="${t#*/}" go build ./...
          done
      - name: staticcheck
        working-directory: installmedia
        env:
          GOTOOLCHAIN: local
        run: go run honnef.co/go/tools/cmd/staticcheck@2026.2.1 ./...

  # platform: its own job, not the linux job's steps, so a macOS build failure skips only this smoke test
  #           and never the linux job's tests, which need no build
  linux-tarball:
    needs: [version-check, build]
    runs-on: ubuntu-latest
    timeout-minutes: 10
    steps:
      - name: Download the build's artifact
        uses: actions/download-artifact@v8
        with: { name: dist-longboat, path: "${{ runner.temp }}/dist" }
      # spec: README.md "What works where" -- the release's own tarball, extracted on Linux, runs longboat: its
      #       help, a refused image (exit 1), a usage error (exit 2), sdk install, which needs macOS (exit 2),
      #       sdk list and sdk fetch, which work here with ubuntu-latest's curl, xz and perl's shasum, and
      #       media list and longboat list, the table of both
      - name: The Linux tarball runs here
        env:
          VER: ${{ needs.version-check.outputs.version }}
        run: |
          set -eu
          x="$RUNNER_TEMP/tarball"
          mkdir -p "$x"
          tar -xzf "$RUNNER_TEMP/dist/longboat-$VER-linux-x86_64.tar.gz" -C "$x"
          lb="$x/opt/mavergreen/longboat/bin/longboat"
          "$lb" --help
          rc=0; "$lb" media verify 10.6 /dev/null 2>"$x/err" || rc=$?
          cat "$x/err"
          [ "$rc" -eq 1 ] && grep -q 'not a disc image' "$x/err" \
            || { echo "::error::media verify 10.6 /dev/null exited $rc, want 1 and 'not a disc image'"; exit 1; }
          rc=0; "$lb" media fetch 10.6 --into "$RUNNER_TEMP/x" || rc=$?
          [ "$rc" -eq 2 ] || { echo "::error::media fetch 10.6 with no source exited $rc, want 2"; exit 1; }
          rc=0; "$lb" sdk install 10.9 2>"$x/err" || rc=$?
          cat "$x/err"
          [ "$rc" -eq 2 ] && grep -q 'longboat sdk install needs macOS for now' "$x/err" \
            || { echo "::error::sdk install 10.9 exited $rc on Linux, want 2 and 'longboat sdk install needs macOS for now'"; exit 1; }
          "$lb" sdk list > "$x/sdks"
          grep -qx "10.9 sdk10-9 available" "$x/sdks" && grep -qx "11.3 sdk11-3 available" "$x/sdks" \
            || { echo "::error::sdk list does not offer 10.9 and 11.3"; exit 1; }
          sdk="$("$lb" sdk fetch 10.9 --into "$RUNNER_TEMP/sdk")"
          want="$RUNNER_TEMP/sdk/with-sdk-settings-json/MacOSX10.9.sdk"
          [ "$sdk" = "$want" ] && [ -f "$sdk/SDKSettings.plist" ] && [ -f "$sdk/SDKSettings.json" ] \
            || { echo "::error::sdk fetch 10.9 printed '$sdk', want $want holding SDKSettings.plist and SDKSettings.json"; exit 1; }
          "$lb" media list > "$x/media"
          grep -qx "10.6 bring-your-own" "$x/media" && grep -qx "10.9 recipe" "$x/media" \
            || { echo "::error::media list does not say 10.6 bring-your-own and 10.9 recipe"; exit 1; }
          "$lb" list > "$x/list"
          cat "$x/list"
          grep -qx "10.6     available  bring your own disc" "$x/list" && grep -qx "10.9     available  available" "$x/list" \
            && grep -qx "11.3     available  -" "$x/list" \
            || { echo "::error::longboat list does not show 10.6 (an SDK and bring-your-own media), 10.9 and 11.3"; exit 1; }

  # spec: shipyard check 29 -- this run's own pkg, installed on Mac OS X 10.9 and run there before publish;
  #       build/vm-acceptance.sh installs the real 10.9 SDK with it and uninstalls both
  # platform: mavericks-vm boots its 10.9 guest under KVM on a Linux runner, so this job spends no macOS
  #           runner; packages: write is the guest image's, which mavericks-vm pulls from GHCR
  vm-test:
    needs: [version-check, build]
    runs-on: ubuntu-latest
    timeout-minutes: 90
    permissions:
      contents: read
      packages: write
    steps:
      - uses: actions/checkout@v7
        with: { persist-credentials: false }
      - uses: actions/download-artifact@v8
        with: { name: dist-longboat, path: dist }
      - name: Install this run's pkg on Mac OS X 10.9 and install the 10.9 SDK with it
        uses: Mavergreen/mavericks-vm@v1
        env:
          LONGBOAT_VERSION_UNDER_TEST: ${{ needs.version-check.outputs.version }}
        with:
          image-key: ${{ secrets.MAVERICKS_VM_KEY }}
          envs: LONGBOAT_VERSION_UNDER_TEST
          run: sh build/vm-acceptance.sh "dist/longboat-$LONGBOAT_VERSION_UNDER_TEST.pkg" "$LONGBOAT_VERSION_UNDER_TEST"

  collect:
    needs: [version-check, build, linux, linux-tarball]
    runs-on: macos-26
    steps:
      - uses: actions/checkout@v7
        with: { fetch-depth: 0, persist-credentials: false }
      - uses: Mavergreen/shipyard/.github/actions/install@v1
      - uses: actions/download-artifact@v8
        with: { pattern: dist-*, merge-multiple: true, path: dist }
      - name: Ingredient pins are well declared
        run: sh "$SHIPYARD_SCRIPTS/check-ingredient-pins.sh"
      - name: Release notes
        run: |
          set -eu
          V="${{ needs.version-check.outputs.version }}"
          sh "$SHIPYARD_SCRIPTS/release-notes.sh" --tag "$V" --version "$V" \
            --product Longboat --min-os 10.9.5 --out dist/RELEASE_NOTES.md
      - name: Record the declared state in the notes
        run: |
          set -eu
          digest="$(sh "$SHIPYARD_SCRIPTS/release-state.sh")"
          sh "$SHIPYARD_SCRIPTS/release-state-record.sh" --notes-file dist/RELEASE_NOTES.md --digest "$digest"
      - name: Sign the pkg and write its feed
        if: needs.version-check.outputs.publish == 'yes'
        env:
          SPARKLE_PRIVATE_KEY: ${{ secrets.SPARKLE_PRIVATE_KEY }}
          GH_TOKEN: ${{ github.token }}
        run: |
          set -eu
          printenv SPARKLE_PRIVATE_KEY | grep -q . || { echo "::error::SPARKLE_PRIVATE_KEY is not visible to this repo"; exit 1; }
          V="${{ needs.version-check.outputs.version }}"
          base="https://github.com/${GITHUB_REPOSITORY}/releases/download/$V"
          sh "$SHIPYARD_SCRIPTS/sign_and_appcast.sh" --product longboat --feed-dir dist \
            --channel-title "Longboat for Mavericks" --version "$V" --pkg-url "$base/longboat-$V.pkg" \
            --notes-file dist/RELEASE_NOTES.md --pkg "dist/longboat-$V.pkg" --min-os 10.9.5
      - name: Unsigned stand-in feeds (never published)
        if: needs.version-check.outputs.publish != 'yes'
        run: sh "$SHIPYARD_SCRIPTS/stand-in-feeds.sh" dist "${{ needs.version-check.outputs.version }}"
      - name: Artifact conformance
        run: |
          set -eu
          facts="$(sh "$SHIPYARD_SCRIPTS/artifact-facts.sh" dist "${{ needs.version-check.outputs.version }}")"
          printf '%s\n' "$facts" | sh "$SHIPYARD_SCRIPTS/check-artifact-conformance.sh"
      - name: The feed is an upgrade on its line
        if: needs.version-check.outputs.publish == 'yes'
        run: |
          set -eu
          sh "$SHIPYARD_SCRIPTS/assert_appcast_upgradeable.sh" --appcast dist/longboat.xml \
            --version "${{ needs.version-check.outputs.version }}" --tag-glob '[0-9]*.[0-9]*'
      - uses: actions/upload-artifact@v7
        with:
          name: mavergreen-longboat
          path: |
            dist/*.pkg
            dist/*.tar.gz
            dist/build-info.txt
            dist/RELEASE_NOTES.md
            dist/*.xml

  scan:
    needs: [version-check, collect]
    if: always() && needs.version-check.outputs.publish == 'yes'
    permissions: { actions: read, contents: read }
    uses: Mavergreen/shipyard/.github/workflows/scan-for-key.yml@v1
    with: { artifact: mavergreen-longboat }
    secrets: { SPARKLE_PRIVATE_KEY: "${{ secrets.SPARKLE_PRIVATE_KEY }}" }

  publish:
    needs: [version-check, collect, scan, vm-test]
    if: needs.version-check.outputs.publish == 'yes'
    permissions: { contents: write }
    uses: Mavergreen/shipyard/.github/workflows/publish-release.yml@v1
    with:
      version: "${{ needs.version-check.outputs.version }}"
      product: longboat
      release-mode: "${{ needs.version-check.outputs.mode }}"
      artifact: mavergreen-longboat
