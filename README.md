# Wine WoW64, with Win16 and WinHelp fixes for Stars!

This is a fork of [wine-mirror/wine](https://github.com/wine-mirror/wine). It follows upstream's
`master` branch and builds a Linux x86_64 WoW64 archive (`--enable-archs=x86_64,i386`) carrying the
fixes in [`patches/`](patches).

## What it publishes

For an upstream `master` commit, a [release here](../../releases) named
`wine-<version>-g<short-sha>-stars.<n>` with:

- `wine-wow64-linux-x86_64.tar.xz`: built from that commit plus the changes in
  [`patches/`](patches), with `bin/`, `lib/`, and `share/` at the root of the archive.
- `SHA256SUMS` for it.

Its notes list the upstream commit and every patch carried. [`builds.md`](builds.md) lists the
builds.

[Mach1212/website](https://github.com/Mach1212/website) consumes the latest release to build the
Stars! session image and automatically rolls new builds out to Stars! pods.

## What it carries

- `patches/user16-ctlcolor-brush/`: Convert the 16-bit `HBRUSH` returned by a 16-bit window's
  `WM_CTLCOLOR` handler into a 32-bit `HBRUSH`, discarding garbage in the upper 16 bits (`DX`).
- `patches/user16-dialog-bold-font/`: Use `FW_BOLD` for 16-bit `DS_SETFONT` dialogs, matching
  Windows 3.1 dialog text and base-unit layout.
- `patches/win32u-activate-zorder/`: Raise activated visible top-level windows in Win32 Z-order
  (preserving owned popups above their owner via `swp_owner_popups`) and bring a disabled window's
  modal popup to the front when the disabled owner is clicked.
- `patches/winex11-unmanaged-zorder/`: Preserve Win32 Z-order for unmanaged (virtual desktop)
  windows when restacking or focusing, do not suppress repeat raises when an earlier raise was a
  no-op, and do not raise a window in Win32 Z-order because X11 exposed it. Keeps owned reports,
  topmost windows, popup menus, drop-down lists, and the next page of a wizard in front.
- `patches/win32u-mono-glyph-metrics/`: Measure text with FreeType's monochrome hinting target
  when font smoothing is off (`GGO_BITMAP`), so text wrapping matches unsmoothed rendering.
- `patches/winhelp-bring-to-front/`: Restore and raise an already-open `winhlp32` window (and any
  active modal dialog owned by it) when `WinHelp` is called again, including for the same topic,
  and transfer foreground activation from the calling process.
- `patches/winhelp-search-app-dir/`: Resolve relative `.hlp` file names beside the calling 16-bit
  or 32-bit executable when not found in the current folder or on `PATH`.
- `patches/riched20-table-cell-decoration-clip/`: Clip `PFM_SPACEBEFORE` and `PFM_SPACEAFTER`
  background fills to the current table cell's width instead of the full view width.
- `patches/winhlp32-index-and-search/`: Implement type-to-filter and multi-topic selection on the
  Help Topics Index tab, and full-text search on the Search tab.

## How it follows upstream

[A workflow](.github/workflows/follow-upstream.yml) runs every 24 hours. It checks `wine-mirror/wine`
`master` and, if this fork has not yet tried that commit with the current `patches/` and `build.sh`,
runs [`build.sh`](build.sh), runs headless verification checks, and publishes the release as latest.

If a patch no longer fits upstream or the build/checks fail, the run fails once, records a draft
release with the `build-key`, and opens an issue assigned to the repository owner. Earlier releases
stay as they are.

## Changing what it carries

- **Carry another change**: add a folder in [`patches/`](patches) with a `title` file and a
  `.patch` file from `git diff` against upstream.
- **A change does not fit a new upstream commit**: add another `.patch` file to its folder written
  for the new upstream code.
- **Stop carrying a change**: delete its folder.

Any change to `patches/` or `build.sh` changes the `build-key`, so the next run rebuilds upstream's
`master` as build `n+1`.

## Branches

`stars` holds the patches, build script, workflow, and build log. `master` is left untouched from
the initial fork.
