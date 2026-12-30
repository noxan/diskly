<img src=".github/icon.png" alt="Diskly icon" width="80" height="80">

# Diskly

A fast, native macOS disk usage visualizer.

Pick a folder and Diskly draws a sunburst of what's eating your space, with the
folder's contents listed largest first beside it. Mark the junk, review it, send
it to the Trash in one pass.

<p>
  <a href="https://github.com/noxan/diskly/releases/latest">
    <img src="https://img.shields.io/badge/⬇%20Download%20Diskly-000000?style=for-the-badge&logo=apple" alt="Download Diskly">
  </a>
</p>

## Screenshots

<table>
  <tr>
    <td><img src="assets/screenshot-home.png" alt="Home" width="480"></td>
    <td><img src="assets/screenshot-scan.png" alt="Scan" width="480"></td>
    <td><img src="assets/screenshot-delete.png" alt="Delete" width="480"></td>
  </tr>
  <tr>
    <td align="center"><sub>Home</sub></td>
    <td align="center"><sub>Scan</sub></td>
    <td align="center"><sub>Delete</sub></td>
  </tr>
</table>

## Performance

Diskly scans in parallel across cores, reads directory entries in bulk via
`getattrlistbulk(2)` — one syscall per batch instead of one `stat` per file —
and walks the tree with `openat(2)` relative to each parent directory, so the
kernel resolves one path component per directory instead of the whole path.
Scans also never trigger iCloud downloads (dataless files are measured, not
materialized).

On a 2024 MacBook Pro (M4, 11 cores) it walks `~/Library` (≈849k items,
≈104 GB) **2–3× faster** than `du`, `ncdu`, and `find + stat` in a
back-to-back comparison, and repeat scans complete in as little as ~4s:

| tool             | time    | items     | MB/s   | vs Diskly |
| ---------------- | ------- | --------- | ------ | --------- |
| **Diskly**       | 12.3s   | 849,067   | 8,445  | 1.00×     |
| `du -sk`         | 25.4s   | —         | 4,057  | 2.06×     |
| `ncdu -1 -o -`   | 30.4s   | —         | 3,415  | 2.47×     |
| `find + stat`    | 39.0s   | 849,067   | 2,664  | 3.17×     |

Reproduce on your own machine:

```sh
make bench                          # cross-tool comparison (default: ~/Library)
make bench BENCH_PATH=~/Developer   # any folder
./bench/bench --quick ~/Library     # Diskly only, best of 3
```

A warm-up scan fills the page cache first, so every tool benefits equally
from kernel caching. Numbers will vary with disk, file-tree shape, core
count, and background load — the relative speedup holds. The optimization
history lives in [bench/PERF_LOG.md](bench/PERF_LOG.md).

## Install

1. **Download** the latest build from [GitHub releases][releases].
2. **Unzip** it and **drag Diskly to Applications**.
3. Optional, for the [`diskly` CLI](#cli): symlink the bundled binary onto your
   `PATH`. Needs a release newer than v0.11.0; app updates update the CLI too.

   ```sh
   sudo mkdir -p /usr/local/bin && sudo ln -sf /Applications/Diskly.app/Contents/Helpers/diskly /usr/local/bin/diskly
   ```

Recent releases are signed and notarized, so macOS won't block them. If you hit an
older unsigned build that shows "Apple could not verify it is free of malware":
right-click Diskly in Applications → **Open** → **Open** in the prompt, or go to
**System Settings → Privacy & Security** and click **Open Anyway**.

[releases]: https://github.com/noxan/diskly/releases/latest

## Features

- **Four views** (toolbar, View menu or ⌘1–4):
  - **Sunburst**: three levels as rings, with a list of the current folder.
  - **Columns**: one column per folder, as in Finder.
  - **Map**: a treemap two levels deep.
  - **Largest Files**: the 100 biggest files below the current folder.
- **Navigate** — click a folder in the sunburst or its list (double-click in Columns
  and Map) or press Return; the chart's centre or ⌘[ goes up, and Home goes back to
  the start screen.
  Space previews, Delete marks.
- **Mark & clean** — stage items for deletion (shown in red), review the total, then
  Move to Trash together.
- **Fast scans** — directories scanned in parallel across cores, with a live item
  count and Cancel.
- **Live preview** — the views fill in while the scan runs. On a whole disk, what
  is still unscanned and what is free hold their place from the start.
- **Automatic updates** — checks for new versions in the background and offers to
  install on quit (via [Sparkle](https://sparkle-project.org)). A "Check for
  Updates…" item lives in the app menu.

## CLI

A tiny command-line front end to the same scanner, handy for shells and coding
agents (call it via Bash). It ships inside the app: see [Install](#install) to put
it on your `PATH`. From source, `make cli` builds `cli/diskly`.

```sh
diskly <path> [--depth N] [--top N] [--json]   # defaults: depth 1, top 20
diskly --help
```

```
$ diskly ~/.cache --top 3
9.4G  /Users/me/.cache  (292419 items)
5.0G    ██████████▋           53% /Users/me/.cache/uv/
1.9G    ████                  20% /Users/me/.cache/whisper/
1.5G    ███▎                  16% /Users/me/.cache/codex-runtimes/
```

Bars and percentages are relative to the parent folder. `--json` emits
`{path, bytes, items, children}` recursively. Sizes are allocated bytes, like the app.

## Build & run

```sh
make open      # build and launch
make share     # build a zip to share with others
make dist      # signed + notarized release (needs config.mk)
```

Requires macOS 26+ and Xcode 26+. The app is not sandboxed. Releases are signed,
notarized and use the hardened runtime; macOS still asks before access to
protected folders such as Desktop and Documents.
