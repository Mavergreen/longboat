name: webkit-reference

# spec: build/webkit-reference.sh, tests/webkit-reference-test.sh test_differences_are_named
#       -- webkit9537-78-2's manifest is compared with a clean 10.9.5 install: CI's mavericks-vm guest. Run by hand
#       only, or on a push to the webkit-reference branch. The guest lists, in the manifest's line format, its own
#       entries at the set's paths, with its OS version and package receipts as # lines; only that listing leaves
#       the guest, and it is the only artifact.
#       No Apple file is copied out or uploaded. A maintainer then runs
#       build/webkit-reference.sh webkit9537-78-2 <the listing> and explains each difference in the manifest.
# platform: GitHub dispatches only a workflow on the default branch, so a push to this branch also runs it; no other
#           workflow here runs on a push to webkit-reference (release and conventions run on main)
on:
  workflow_dispatch:
  push:
    branches: [webkit-reference]

permissions:
  contents: read

jobs:
  # platform: mavericks-vm boots its clean 10.9 guest under KVM on a Linux runner; packages: write is the guest
  #           image's, which mavericks-vm pulls from GHCR, as release.yml's vm-test job has it
  reference-10-9:
    runs-on: ubuntu-latest
    timeout-minutes: 60
    permissions:
      contents: read
      packages: write
    steps:
      - uses: actions/checkout@v7
        with: { persist-credentials: false }
      - name: List the clean 10.9 guest's entries at webkit9537-78-2's paths
        uses: Mavergreen/mavericks-vm@v1
        with:
          image-key: ${{ secrets.MAVERICKS_VM_KEY }}
          run: |
            set -eu
            out=webkit-reference-10.9.tsv
            {
              sw_vers | sed 's/^/# /'
              pkgutil --pkgs | LC_ALL=C sort | sed 's/^/# receipt: /'
              sh build/webkit-reference.sh list webkit9537-78-2 /
            } > "$out.part"
            mv "$out.part" "$out"
            grep -vc '^#' "$out"
      - name: Check that the listing holds paths and hashes only
        run: |
          set -eu
          f=webkit-reference-10.9.tsv
          awk -F '\t' '/^#/ { next }
            ($1 == "d" && NF == 2) || ($1 == "l" && NF == 3) { next }
            $1 == "f" && NF == 4 && ($2 == "-" || $2 == "x") && length($3) == 64 && $3 !~ /[^0-9a-f]/ { next }
            { print "line " NR " is no manifest line"; bad = 1 } END { exit bad }' "$f"
      - uses: actions/upload-artifact@v7
        with:
          name: webkit-reference-10.9
          path: webkit-reference-10.9.tsv
          if-no-files-found: error
