# Scan performance log

Loop-maintained record of optimization ideas and their measured impact.
Benchmark: `make bench` (full cross-tool) or `./bench/bench --quick ~/Library`
(Diskly-only, warm cache, best of 3). Machine-local numbers — compare only
against entries from the same machine/path. Run-to-run variance on this
machine is large (background system activity); trust interleaved A/B
best-of-N minimums, not single runs.

## Baseline (2026-07-01, ~/Library: 849k items, 103.9 GB, 11 cores)

- Original scanner (full-path `open()` per dir, `stat()` per dir in
  DirRegistry): **best 11.5–16.8s** across sessions.
- `sample`-profile of a scan: nearly all worker-thread time blocked in the
  `open()` syscall inside `Scanner.entries` — not getattrlistbulk, not CPU.

## Ideas tried

| # | Idea | Result | Verdict |
|---|------|--------|---------|
| 1 | `setiopolicy_np` dataless-off (never materialize iCloud files during scan) | No measurable delta (noise ±50%), but correctness win — scanner must not trigger downloads | KEEP |
| 2 | `openat(2)` recursion: hold parent dir fd, open children by single component; `fstat(fd)` in DirRegistry instead of full-path `stat()`; RLIMIT_NOFILE→10240 | Interleaved A/B: A best 11.51/11.79s vs B best **6.34/8.58s** → **~1.5–1.8×** | KEEP — landed in Scanner.swift + Model.swift + bench.swift |
| 3 | `--quick` bench mode (Diskly-only, best-of-3) | Tooling, not perf — makes iteration cheap | KEEP |
| 4 | Skip `withTaskGroup` for leaf dirs (no subdirs) and single-subdir chains (recurse inline) | Best 3.98/4.77s vs 4.13/6.65s — ~4%, matches the ~6% of profile samples in group machinery; within noise but structurally free | KEEP — landed in Model.swift + bench.swift |
| 5 | getattrlistbulk buffer 64 KiB / 1 MiB (vs 256 KiB) | All variants hit the same ~4.2–4.5s floor — no signal | NO EFFECT — stay at 256 KiB |
| 6 | ScanGate limit 2×cores | 4.10/4.33s vs 4.34/4.54s — no signal | NO EFFECT — stay at cores |
| 7 | Lazy FileNode.url (app only; derive URL from parent chain on demand, id → ObjectIdentifier, marks keyed by identity, registry path threaded as string) | Micro-bench: eager URL+path = 1.50s CPU per 850k nodes vs 0.09s string concat (16×); also drops ~850k retained URL objects (~100+ MB). Invisible to bench/bench (its Node has no URL) — app-side win only | KEEP — landed in Model.swift + TreemapView.swift; Release build OK |

## Post-openat profile (2026-07-02)

`sample` of bench_b: time now dominated by the necessary syscalls —
getattrlistbulk (395 leaf samples) and openat (~330) — plus withTaskGroup
machinery (255, addressed by idea 4) and String alloc/append traffic
(~100 across String(cString:), path concat, swift_allocObject). The scan is
now essentially syscall-bound; remaining ideas are second-order.

## Final cross-tool numbers (2026-07-02, make bench, ~/Library 849k items)

| tool | time | vs Diskly |
|---|---|---|
| Diskly | 12.31s (single shot; best-of-3 floor is ~4.1s) | 1.00× |
| du -sk | 25.35s | 2.06× |
| ncdu -1 -o - | 30.44s | 2.47× |
| find + stat | 39.01s | 3.17× |

## Loop concluded (2026-07-02)

Scan is syscall-bound: openat + getattrlistbulk per directory is the
necessary kernel work. Best-of-3 went from 11.5–16.8s → ~4.1s (~3–4×).
Remaining CPU-side ideas (lock traffic, string interning) each measure
below the machine's noise floor — not worth the complexity.

**Open items for a human:**
1. GUI smoke test after the FileNode identity change (scan, select, mark,
   Quick Look, "Other" aggregate) — the loop's attempt hit a locked screen.
2. Review + commit the working-tree changes (Scanner.swift, Model.swift,
   TreemapView.swift, bench/bench.swift, this file).

## Post-conclusion finding: app scan ran ON THE MAIN THREAD (2026-07-02)

User reported progressive UI freezes during scans. Profiling the real app
(`sample` + Instruments Time Profiler while scanning) showed 85% of
main-thread samples INSIDE Scanner.build/openat/getattrlistbulk: the target
builds with `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` +
`SWIFT_APPROACHABLE_CONCURRENCY = YES`, under which the scan's async funcs
and every task-group child they spawn ran main-actor — the app's scan was
effectively serial on the UI thread. The bench never saw this because
swiftc compiles without those flags: all bench numbers were real, but the
app never got them.

Fix: `@concurrent` on `Scanner.scanStreaming` and `Scanner.build`
(Model.swift). Verified with a second profile: app CPU went ~50% → ~540%
during a scan, and the main thread shows zero scan frames (idle event loop).

Lesson: when a GUI target and a CLI harness share code, profile the GUI
target too — build settings can change execution semantics.

Post-fix app profile (10s sample mid-scan): worker threads match the bench
profile exactly — getattrlistbulk 2473 leaf samples, openat 1557, then a
long tail (shouldWalk 215, allocs ~600, String(cString:) 107, fstat 106).
Main thread ~95% idle; ~500ms/10s in AppKit/CoreAnimation display updates
from the 10fps redraw loop. UI has ample headroom; scan is syscall-bound
in the app too. RSS during a large scan: ~390 MB.

## Ideas rejected as below noise / not worth it

- ScanProgress/itemCount lock traffic (already per-dir).
- Benchmark variance hunt: same binary swings 4–24s with a stable ~4.1s
  floor and recurring ~7.5s/~12s modes — external contention (mds etc.).

## Shared data counted once (2026-12-29)

Accounting change, not an optimization; recorded for its cost. Interleaved A/B,
minimums, warm cache. Different machine state from the entries above.

| path | items | old | new | old total | new total |
|---|---|---|---|---|---|
| ~/Library (8 runs) | 624k | 3.17s | 2.94s | 68.5 GB | 67.4 GB |
| clone-heavy dev tree (15 runs) | 1.46M | 2.70s | 2.66s | 20.0 GB | 8.2 GB |
| `/`, CLI (3 runs) | 10.9M | 44.5s | 43.2s | 437 GB | 337 GB |

Peak RSS +8 MB on the 1.46M-item tree.

- `ATTR_CMNEXT_CLONEID`: cheap. Used for every file.
- `ATTR_CMNEXT_CLONE_REFCNT` or `EXT_FLAGS`: **~40% more wall, ~60% more CPU**
  on the clone-heavy tree. Rejected; same totals without them.
- `ATTR_CMNEXT_PRIVATESIZE`: not used (very slow, and charging it would
  undercount blocks that only diverged clones share).

### Follow-up: id → charged size (dictionary instead of set)

Interleaved, 15 runs each, against b2a3cfd; load 5–10, so read with care.

| path | items | old wall / CPU min | new wall / CPU min |
|---|---|---|---|
| ~/Library | 586k | 3.18s / 5.64s | 2.97s / 5.43s |
| node_modules-heavy project | 1.03M | 1.45s / 6.89s | 1.58s / 6.16s |

No measurable cost. Equal ids with different sizes (137 on `/`) take one
`getattrlistat` for `EF_MAY_SHARE_BLOCKS`: system MobileAsset files carry small
clone ids that collide between unrelated files (400 MB was hidden).

### Follow-up: each (clone id, size) once, no flag lookup

Interleaved, 12 runs each, against a88899d; load 4–7. Minimums.

| path | items | old wall / CPU | new wall / CPU |
|---|---|---|---|
| node_modules-heavy project | 1.03M | 1.54s / 6.12s | 1.44s / 6.18s |
| ~/Library | 587k | 2.98s / 4.29s | 3.28s / 4.45s |

Mixed sign, so noise-level. This replaces the `getattrlistat` flag lookup above.
