# Longboat

Longboat gets you an SDK, or install media, for a particular OS X, and the Xcode and Command Line Tools
that run on Mavericks.

It is an unofficial community tool, not affiliated with Apple. SDKs are fetched from third-party mirrors
onto your own machine and never redistributed.

## Getting an SDK

```sh
sudo longboat sdk install 10.9
```

It fetches the pinned SDK, checks its SHA-256, installs it as its own package, and prints where it is:

```
/usr/local/mavergreen/sdk10-9/SDKs/MacOSX10.9.sdk
```

Build against it:

```sh
clang -isysroot /usr/local/mavergreen/sdk10-9/SDKs/MacOSX10.9.sdk -mmacosx-version-min=10.9 hello.c
```

`longboat sdk list` shows the SDKs on offer and which are installed: every one from 10.1.5 to 26.1 that can be
checked, the ones up to 10.8 each matched file for file against the SDK in Apple's own Xcode. 11.3's lands at
`/usr/local/mavergreen/sdk11-3/SDKs/MacOSX11.3.sdk`. 26.1 is not a Mavergreen build target, but some projects
that run on 10.9 build against it. To remove one, run `sudo longboat sdk uninstall 10.9`.

`longboat sdk fetch 10.9 --into DIR` puts the SDK in a directory of your own instead, without root and
without installing anything. Use the path it prints: for 10.9 that's
`DIR/with-sdk-settings-json/MacOSX10.9.sdk`, which adds the `SDKSettings.json` swiftc needs. A build that patches
the SDK, as Aqua WebKit's bootstrap does to 26.1, needs a fetched one: an installed SDK belongs to root.

## Getting install media

```sh
longboat media fetch 10.9 --into ~/installers
```

It puts 10.9's `InstallESD.dmg` in `~/installers`, downloaded from Apple, and prints its path. Nothing
takes that name until it has passed 10.9's pins: media is trusted by what it holds, not by where it came
from.

10.6 has no download: Apple doesn't serve it. Bring an image of a retail Snow Leopard DVD:

```sh
longboat media fetch 10.6 --into ~/installers --source-file ~/snow-leopard.iso
```

`longboat media verify 10.6 IMAGE` checks an image you already have. `longboat media list` shows the
versions Longboat knows.

Mavergreen's Packer plugin, packer-plugin-macosx, doesn't need Longboat: it checks whatever media you give
it with the same checks. Longboat is for getting the media onto your machine yourself, for UTM, a real
Mac, a 10.9 box or a Linux/KVM host, and a file it fetched is one the plugin accepts.

## Getting an Xcode or the Command Line Tools for Mavericks

```sh
sudo longboat xcode install 6.2
```

It fetches the pinned Xcode 6.2, the last that runs on Mavericks, checks its SHA-256, and copies `Xcode.app` out.
Nothing is packaged until Apple's own signature on that copy checks out. It installs as its own package,
never in `/Applications`, and prints where it is and how to use it:

```
/usr/local/mavergreen/xcode6-2/Xcode.app
use it with: DEVELOPER_DIR=/usr/local/mavergreen/xcode6-2/Xcode.app/Contents/Developer
its first use may ask you to run: sudo /usr/local/mavergreen/xcode6-2/Xcode.app/Contents/Developer/usr/bin/xcodebuild -license
```

Longboat never runs `xcode-select` and never accepts Apple's licence for you. It needs about 17 GB free
while it works.

Apple's Command Line Tools 6.2 for Mavericks come straight from Apple's software-update service:

```sh
sudo longboat clt install 6.2
```

That installs them as their own package at `/usr/local/mavergreen/clt6-2/CommandLineTools`, for
`DEVELOPER_DIR`, with headers from an SDK. A build that needs the real `/usr/include` can have Apple's own
installer put them where Apple does instead, after the same checks:

```sh
sudo longboat clt install 6.2 --system
```

That is not a Longboat package, and removing it is Apple's way. It stops if a Command Line Tools is already
installed, unless you add `--reinstall`. Either way, Apple's signatures on the packages are checked until they expire on
2029-04-14; after that the pins alone decide.

`longboat xcode list` and `longboat clt list` show what's on offer; `uninstall` removes a package; `fetch
6.2 --into DIR` downloads and checks without installing, on Linux too.

## Getting a period WebKit

```sh
sudo longboat webkit install 10.9
```

A set is the WebKit that shipped with an OS X, with the headers to build against it, as a Mavergreen product
of its own. There are two: `webkit9537-78-2` for 10.9 and `webkit6534-59-10` for 10.6. Longboat assembles
the one you name on your machine from Apple's own downloads, checks each against its SHA-256 pin, checks the
finished tree file for file against a manifest committed here, and installs it at
`/usr/local/mavergreen/webkit9537-78-2/` (or `webkit6534-59-10`). No Apple file is ever in this repository
or in a release. `longboat webkit list` shows what's on offer, `uninstall` removes a set, and `fetch 10.9
--into DIR` assembles one into `DIR` without root, on Linux too. On a Mac, Apple's package signatures are
checked as well, until they expire on 2029-04-14; after that, and off a Mac, the pins alone decide.

## What works where

`longboat list` shows both jobs at once, one line per OS X version.

| | Mac | Linux |
| --- | --- | --- |
| `longboat list` | yes | yes |
| `longboat sdk list`, `sdk fetch` | yes | yes, with `curl`, `xz` and `shasum` |
| `longboat sdk install`, `sdk uninstall` | yes, as root | not yet: it says so |
| `longboat media list`, `media fetch`, `media verify` | yes | yes |
| `longboat xcode`, `clt` and `webkit`: `list`, `fetch` | yes | yes |
| `longboat xcode`, `clt` and `webkit`: `install`, `uninstall` | yes, as root | no: it builds a macOS package and installs it with Apple's `installer`, which only a Mac has |

On a Mac, install Longboat's `.pkg` from the [latest release](https://github.com/Mavergreen/longboat/releases/latest);
it keeps itself up to date. On Linux, unpack the same release's `longboat-<version>-linux-x86_64.tar.gz`,
listed in its `SHA256SUMS`, and run `opt/mavergreen/longboat/bin/longboat`. Its manual page is
`opt/mavergreen/longboat/share/man/man1/longboat.1`.

## More

`man longboat` has every command and flag, where things go, the exit codes, and the commands' earlier
spellings, which still work. [docs/DEVELOPING.md](docs/DEVELOPING.md) is for working on Longboat itself.
