# Changelog

## Unreleased

### Added
- `diskly` command-line tool, bundled in Diskly.app (or `make cli`): size breakdown with bar chart or JSON, for shells and agents; see `diskly --help`
- cleanup targets for Ardia and Zen browser caches, Codex runtimes, and the Photos search index (Photos must be quit)
- Home button in the toolbar, back to the home screen
- File menu: Choose Folder (⌘O) and Open Recent
- four ways to look at a scan, picked in the toolbar, the View menu or with ⌘1–4: Sunburst (default, with a list beside it), a two-level Map, Columns and Largest Files
- live preview of a running scan: folders fill in as they are walked, with fixed order and colours, and a whole disk shows its not yet scanned and free space from the start (Move to Trash waits for the scan to finish)
- "Shared" rows for folders and files whose data is counted elsewhere
- "Not in scan" entry on whole-disk scans: used space the scan did not find in files
- count of unreadable folders (cloud-only ones excluded), with a shortcut to Full Disk Access settings; `diskly --json` reports it as `unreadable`

### Changed
- sunburst: one click opens a folder (in the chart and its list), hovering shows a folder's contents beside the chart, and the centre is an up button
- order and colours stay as they were when a scan ends
- the sidebar is gone: a path bar at the bottom holds the breadcrumbs, scan progress and what the scan left out; the toolbar has Up (⌘[)
- colours show which folder something belongs to instead of its file type
- home screen looks like a scan before it starts: click the disk's ring to scan it, or pick a disk, your home folder or a folder in the list beside it; Clean Up sits below; Reclaimed stats are also on the Clean Up screen
- disks and the home folder scan directly, without the folder picker; recent folders moved to File > Open Recent
- the toolbar and path bar stay put on every screen
- disk rows on the home screen count purgeable space as used, matching what scans are compared against

### Fixed
- crashes and wrong totals when trashing items during or right after a folder rescan
- APFS clones (e.g. bun's `node_modules`) and hardlinks count once instead of once per copy
- items marked inside a marked folder are no longer counted twice
- the Delete key now marks items, not only backspace
- the map no longer shows outdated tiles after a change below its largest one
- network mounts, grafted system images and, on `/` scans, other mounted disk images no longer inflate totals

## v0.11.0 — 2026-11-02

### Changed
- replaced the app icon with a layered Liquid Glass design


## v0.10.0 — 2026-11-02

### Added
- undo for cleanups, replacing the confirmation prompt shown before each clean

### Changed
- folder picker opens asynchronously so the app stays responsive while it loads
- improved accessibility to better follow macOS Human Interface Guidelines

### Fixed
- undo for cleanups now restores file permissions correctly


## v0.9.1 — 2026-10-01

### Fixed
- fixed full disk scan crash on negative device IDs


## v0.9.0 — 2026-09-01

### Added
- Per-folder rescan: right-click a folder to rescan just that subtree
- Ejected disks automatically removed from the welcome screen

### Changed
- Optimized disk scanning performance, especially for Nix packages

### Fixed
- Scanner task stalls and slow full-disk scans
- Volume usage accounting to match macOS behavior


## v0.8.0 — 2026-08-07

### Added
- display lifetime reclaimed space history with per-origin breakdown and 30/90/365-day charts


## v0.7.2 — 2026-08-06

### Added
- add safe browser caches


## v0.7.1 — 2026-08-06

### Added
- add cleanup feedback link
- add more package and build caches


## v0.7.0 — 2026-08-06

### Added
- split cleanup into safe and prune modes
- add common app cache targets

### Changed
- move prune mode into advanced menu


## v0.6.0 — 2026-08-06

### Added
- Bun, Docker, Homebrew, and common developer cache cleanup targets
- cache size preview for cleanup operations
- cleanup target grouping and full cleanup option

### Changed
- redesigned cleanup interface with full-screen view, scrollable targets, and improved navigation
- multi-directory cache target support

### Fixed
- cleanup scan oversubscription and performance
- error display for cleanup operations
- locate tools and caches in non-standard installation paths
- improve cache cleanup in Trash and sandbox environments


## v0.5.0 — 2026-07-02

### Changed
- scanning is ~3-4x faster with optimized directory traversal and concurrent operations

### Fixed
- distribution archive output path in release builds
- version bumping now uses full semantic versions (X.Y.Z)


## v0.4.1 — 2026-07-01

### Added
- add automatic background update checking with a "Check for Updates…" menu item

