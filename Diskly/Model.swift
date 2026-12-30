//
//  Model.swift
//  Diskly
//
//  Disk scanning model + app state.
//

import Foundation
import AppKit
import Synchronization

// MARK: - Display name

/// Resolve a human-friendly name for `url`. For a volume root (the boot
/// volume "/", or any mounted volume under /Volumes), return the volume's
/// localized name (e.g. "Macintosh HD") instead of the literal path.
func displayName(for url: URL) -> String {
    // Volume roots: "/" (boot) and "/Volumes/<name>" (mounted). For these,
    // lastPathComponent is "/" or the volume name but we want the volume's
    // own localized label, not the bare path component.
    let keys: Set<URLResourceKey> = [.isVolumeKey, .volumeLocalizedNameKey]
    if let v = try? url.resourceValues(forKeys: keys),
       v.isVolume == true,
       let name = v.volumeLocalizedName, !name.isEmpty {
        return name
    }
    let leaf = url.lastPathComponent
    return leaf.isEmpty ? "/" : leaf
}

// MARK: - File tree

/// A node in the scanned file tree. Plain class (not observed) — the tree is
/// large; the UI observes `AppModel` and reads `AppModel.version` to refresh.
nonisolated final class FileNode: Identifiable, Equatable, @unchecked Sendable {
    let name: String
    let isDirectory: Bool
    /// Holds data that is charged elsewhere. Folders: somewhere below.
    var isShared = false
    var size: Int64
    var children: [FileNode]
    /// What data `size` is charged for (nil for zeroed copies),
    /// so a folder rescan doesn't charge clones/hardlinks a second time.
    var shareKey: ShareKey?
    unowned let parent: FileNode?
    /// Set only on parentless roots and the synthetic aggregate node. Every
    /// other node derives its URL from the parent chain on demand — eagerly
    /// building and storing a URL per node cost ~1.5s CPU per 850k nodes
    /// (measured; 16× the cost of string concat) plus a URL object per node.
    private let fixedURL: URL?

    var url: URL { fixedURL ?? parent!.url.appendingPathComponent(name) }

    // Set on the synthetic "Other" node that merges the small-item tail.
    var isAggregate = false
    var aggregatedCount = 0

    var id: ObjectIdentifier { ObjectIdentifier(self) }

    static func == (lhs: FileNode, rhs: FileNode) -> Bool { lhs === rhs }

    init(name: String, isDirectory: Bool, size: Int64 = 0,
         children: [FileNode] = [], parent: FileNode?, fixedURL: URL? = nil) {
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
        self.children = children
        self.parent = parent
        self.fixedURL = fixedURL
    }

    private var _sorted: [FileNode]?
    private var _display: [FileNode]?

    /// Children worth showing, largest first. Cached; call `invalidate()` after
    /// mutating `children`.
    var sortedChildren: [FileNode] {
        if let s = _sorted { return s }
        let s = children.filter { $0.size > 0 }.sorted { $0.size > $1.size }
        _sorted = s
        return s
    }

    /// Display children: big items individually, the small tail merged into one
    /// "Other" node. Drives the treemap and the list identically. Cached.
    ///
    /// "Small" is dynamic: under 1% of this folder's size. Only kicks in for
    /// busy folders (>12 children) and when it actually merges ≥2 items.
    var displayChildren: [FileNode] {
        if let d = _display { return d }
        let kids = sortedChildren
        let result: [FileNode]
        // Don't re-group inside an already-aggregated node — that would nest
        // "Other" inside "Other" forever; show its items in full instead.
        if !isAggregate, kids.count > 12, size > 0 {
            let threshold = Int64(Double(size) * 0.01)
            let bigCount = kids.prefix { $0.size >= threshold }.count
            let small = kids[bigCount...]
            if small.count >= 2 {
                let other = FileNode.aggregate(of: Array(small), parent: self)
                result = Array(kids[..<bigCount]) + [other]
            } else {
                result = kids
            }
        } else {
            result = kids
        }
        _display = result
        return result
    }

    func invalidate() { _sorted = nil; _display = nil }

    /// Every row worth listing: sized children, then those that are empty only
    /// because their data is counted elsewhere.
    var listedChildren: [FileNode] {
        let shared = children.filter { $0.size == 0 && $0.isShared }
        return shared.isEmpty ? sortedChildren
            : sortedChildren + shared.sorted { $0.name < $1.name }
    }

    /// Recompute `size` and the shared flag from the children.
    func total() {
        size = children.reduce(0) { $0 + $1.size }
        isShared = children.contains { $0.isShared }
        invalidate()
    }

    /// True if this node or a folder above it is in `ids`.
    func isWithin(_ ids: Set<ObjectIdentifier>) -> Bool {
        var n: FileNode? = self
        while let c = n {
            if ids.contains(c.id) { return true }
            n = c.parent
        }
        return false
    }

    /// The entry of `shown` that represents `node`: itself, the nearest folder
    /// above it, or the "Other" holding one of those.
    static func standIn(for node: FileNode?, among shown: [FileNode]) -> FileNode? {
        // How far up from `node` each folder is, then one pass over `shown`:
        // lists can be 100k long and ask on every redraw.
        var height: [ObjectIdentifier: Int] = [:]
        var n = node
        while let c = n { height[c.id] = height.count; n = c.parent }
        var best: (node: FileNode, height: Int)?
        for entry in shown where !height.isEmpty {
            let h = entry.isAggregate
                ? entry.children.lazy.compactMap { height[$0.id] }.first
                : height[entry.id]
            if let h, h < best?.height ?? .max { best = (entry, h) }
            if h == 0 { break }
        }
        return best?.node
    }

    /// The largest files below this folder. Runs off the main thread: reads only
    /// `children`, `size` and `isDirectory`, never the cached child lists.
    /// Stops early (with a partial result) when the task is cancelled.
    func largestFiles(limit: Int) -> [FileNode] {
        var top: [FileNode] = []                  // largest first
        var pending = [self]
        while let folder = pending.popLast() {
            if Task.isCancelled { break }
            // Nothing inside a folder can be larger than the folder.
            if top.count == limit, folder.size <= top[limit - 1].size { continue }
            for child in folder.children {
                if child.isDirectory { pending.append(child); continue }
                guard child.size > 0,
                      top.count < limit || child.size > top[limit - 1].size else { continue }
                var low = 0, high = top.count
                while low < high {
                    let mid = (low + high) / 2
                    if top[mid].size >= child.size { low = mid + 1 } else { high = mid }
                }
                top.insert(child, at: low)
                if top.count > limit { top.removeLast() }
            }
        }
        return top
    }

    /// Shared data charged anywhere in this subtree, outside `skipped`.
    func claims(excluding skipped: FileNode) -> Set<Claim> {
        var claimed: Set<Claim> = []
        var pending = [self]
        while let n = pending.popLast() {
            if n === skipped { continue }
            if let key = n.shareKey { DirRegistry.claim(key, size: n.size, in: &claimed) }
            pending += n.children
        }
        return claimed
    }

    /// The synthetic node standing in for the merged small-item tail. It carries
    /// the real children, so it opens like any other folder.
    static func aggregate(of children: [FileNode], parent: FileNode) -> FileNode {
        let total = children.reduce(Int64(0)) { $0 + $1.size }
        let n = FileNode(name: "Other", isDirectory: true,
                         size: total, children: children, parent: parent,
                         fixedURL: parent.url.appendingPathComponent(".__diskly_other__"))
        n.isAggregate = true
        n.isShared = children.contains { $0.isShared }
        n.aggregatedCount = children.count
        return n
    }
}

// MARK: - Scan progress + node buffer

/// Live item counter shared with the running scan. Locked per directory (not
/// per file) so counting adds no measurable cost to the hot path.
nonisolated final class ScanProgress: @unchecked Sendable {
    private struct State { var count = 0; var bytes: Int64 = 0 }
    private let state = Mutex(State())
    func add(_ n: Int, bytes: Int64 = 0) {
        state.withLock { $0.count += n; $0.bytes += bytes }
    }
    var count: Int { state.withLock { $0.count } }
    var bytes: Int64 { state.withLock { $0.bytes } }
}

/// What a running scan tells the main actor about the folders near the root.
nonisolated enum ScanEvent: Sendable {
    /// Entries of a live folder, published before what is below them is walked.
    case found(FileNode, [FileNode])
    /// A live folder is fully walked: its final children.
    case finished(FileNode, [FileNode])
}

/// Carries a scan's events to the main actor, in order.
nonisolated final class NodeBuffer: @unchecked Sendable {
    typealias Credits = [ObjectIdentifier: (node: FileNode, bytes: Int64)]
    private let state = Mutex((events: [ScanEvent](), credits: Credits()))

    func found(_ folder: FileNode, _ nodes: [FileNode]) {
        guard !nodes.isEmpty else { return }
        state.withLock { $0.events.append(.found(folder, nodes)) }
    }

    /// Bytes found too deep to be published yet, below the live `folder`.
    func credit(_ folder: FileNode, bytes: Int64) {
        guard bytes != 0 else { return }
        state.withLock { $0.credits[folder.id, default: (folder, 0)].bytes += bytes }
    }

    func finished(_ folder: FileNode, _ children: [FileNode]) {
        state.withLock {
            $0.credits[folder.id] = nil     // the children's sizes include them
            $0.events.append(.finished(folder, children))
        }
    }

    /// Apply the events first, then the credits: a folder's `found` always
    /// precedes its credits.
    func drain() -> (events: [ScanEvent], credits: Credits) {
        state.withLock { s in
            defer { s = ([], [:]) }
            return (s.events, s.credits)
        }
    }
}

// MARK: - Scanner tree builder
//
// `Scanner` itself, plus `ScanGate`, `DirRegistry`, and the bulk-read primitive
// `entries(of:)`, live in Scanner.swift so the benchmark can compile those
// against bench.swift without pulling in `FileNode` or any AppKit. The
// tree-builder below binds those primitives to the live UI tree via `FileNode`,
// so it stays here with the rest of the app state.

extension Scanner {

    /// Folders up to this far below the scan root are published while the
    /// scan walks them.
    nonisolated static var liveLevels: Int { 3 }

    private struct Context: Sendable {
        let gate: ScanGate
        let progress: ScanProgress
        let registry: DirRegistry
        let buffer: NodeBuffer?     // nil: only the counter is wanted
        let liveLevels: Int
    }

    /// Scan `root`'s contents into `parent`, reporting to `buffer`. The scanner
    /// never writes to `parent` or to a folder up to `liveLevels` below it: once
    /// published, those belong to the main actor, which applies the events.
    /// Deeper subtrees are built here and handed over finished.
    // @concurrent: the target builds with default-MainActor isolation +
    // approachable concurrency, under which these async funcs (and every
    // task-group child they spawn) otherwise run ON THE MAIN THREAD — a
    // profiler showed 85% of main-thread time inside the scan, serializing
    // it and freezing the UI. @concurrent pins them to the global executor.
    @concurrent
    static func scanStreaming(_ root: URL, parent: FileNode, progress: ScanProgress,
                              registry: DirRegistry? = nil, buffer: NodeBuffer? = nil,
                              liveLevels: Int = liveLevels) async {
        // Kills mount / firmlink / clone / hardlink double counts.
        let context = Context(
            gate: ScanGate(limit: ProcessInfo.processInfo.activeProcessorCount),
            progress: progress, registry: registry ?? DirRegistry(rootPath: root.path),
            buffer: buffer, liveLevels: liveLevels)
        await build(parent, parentFD: AT_FDCWD, name: root.path, path: root.path,
                    level: 0, owner: parent, context)
    }

    /// Walk a directory: plain files inline; subdirectories in parallel while
    /// gate slots are free, otherwise recursed inline. The directory is opened
    /// via openat(2) relative to the parent's fd (single-component path
    /// resolution — full-path open() was the measured scan bottleneck); the fd
    /// stays open until the subtree finishes so children can do the same.
    /// `owner` is the nearest live folder above a deep `node`.
    @concurrent
    private static func build(_ node: FileNode, parentFD: Int32, name: String,
                              path: String, level: Int, owner: FileNode,
                              _ context: Context) async {
        if Task.isCancelled { return }       // bail fast when the scan is cancelled
        let live = level <= context.liveLevels
        var kids: [FileNode] = []
        // A live folder is reported however it ends, unless it is cut short.
        defer { if live, !Task.isCancelled { context.buffer?.finished(node, kids) } }
        let start = Date()
        defer { if level == 1 { reportSlow("top-level folder", path: path, since: start) } }
        let fd = openDir(at: parentFD, name, path: path, registry: context.registry)
        guard fd >= 0 else { return }
        defer { close(fd) }
        // Skip a physical directory we've already walked. Firmlinks expose the
        // same inode via multiple paths (e.g. /Users and /System/Volumes/Data/Users);
        // recursing into both double-counts every byte on the Data volume. The
        // node stays in the tree (path visible) but its subtree is not walked,
        // so its size stays 0. `path` is threaded down as a plain string —
        // deriving it from node.url would rebuild the URL chain per directory.
        guard context.registry.shouldWalk(path: path, fd: fd) else { return }
        let contents = entries(fd: fd, path: path, registry: context.registry)
        let bytes = contents.reduce(Int64(0)) { $0 + $1.size }
        context.progress.add(contents.count, bytes: bytes)
        if !live { context.buffer?.credit(owner, bytes: bytes) }

        kids.reserveCapacity(contents.count)

        // Files inline; collect subdirs first so leaf dirs (most dirs) and
        // single-subdir chains never pay for task-group setup. Symlinks are
        // never followed — avoids loops and double-counting.
        var dirs: [(node: FileNode, name: String)] = []
        for e in contents {
            let child = FileNode(name: e.name, isDirectory: e.isDir, parent: node)
            if e.isDir && !e.isLink {
                dirs.append((child, e.name))
            } else {
                child.size = e.size
                child.shareKey = e.shared
                child.isShared = e.isShared
                kids.append(child)
            }
        }
        if live {
            context.buffer?.found(node, level < context.liveLevels ? kids + dirs.map(\.node) : kids)
        }
        let below = live ? node : owner
        let prefix = path == "/" ? "/" : path + "/"
        if dirs.count == 1 {
            // One subdir: nothing to run in parallel with — recurse inline.
            let (child, name) = dirs[0]
            await build(child, parentFD: fd, name: name, path: prefix + name,
                        level: level + 1, owner: below, context)
            kids.append(child)
        } else if dirs.count > 1 {
            await withTaskGroup(of: FileNode.self) { group in
                for (child, name) in dirs {
                    if Task.isCancelled { break }
                    let childPath = prefix + name
                    if context.gate.tryAcquire() {
                        group.addTask {
                            defer { context.gate.release() }
                            await build(child, parentFD: fd, name: name, path: childPath,
                                        level: level + 1, owner: below, context)
                            return child
                        }
                    } else {
                        await build(child, parentFD: fd, name: name, path: childPath,
                                    level: level + 1, owner: below, context)
                        kids.append(child)
                    }
                }
                for await c in group { kids.append(c) }
            }
        }
        if !live {
            node.children = kids
            node.total()
        }
    }
}

// MARK: - App state

@Observable
final class AppModel {
    var root: FileNode?
    var path: [FileNode] = []          // navigation stack; last == folder on screen
    var selected: FileNode?
    var hovered: FileNode?             // under the pointer (sunburst, map)
    var isScanning = false
    /// Live folders the running (or cancelled) scan has not finished walking.
    private(set) var unfinished: Set<ObjectIdentifier> = []
    var scannedCount = 0               // live item count during a scan
    var scannedBytes: Int64 = 0        // live bytes seen during a scan
    var scanningNode: FileNode?
    var version = 0                    // bumped on tree mutation to force redraw
    var unreadable: [String: Int32] = [:]  // directory path → errno
    /// Used space the last full scan of a whole disk didn't find. A figure of
    /// that moment: trashing and folder rescans leave it alone, because used
    /// space re-read later includes whatever still sits in the Trash.
    private(set) var notInScan: Int64?
    /// Space of the scanned disk, read once when the scan starts. Nil for a folder.
    private(set) var disk: DiskSpace?
    /// The full scan was cancelled: what is missing was not looked at.
    private var incomplete = false
    /// Moved to the Trash since the scan: still on the disk, no longer found.
    private var trashed: Int64 = 0
    /// Nothing may be trashed while a folder rescan reads the tree off the main
    /// thread, or walks a folder whose ancestors it needs alive.
    private(set) var isReadingTree = false
    private(set) var isRescanningFolder = false
    /// A half-scanned folder must not be trashed under the scanner.
    var canTrash: Bool { !isScanning && !isReadingTree && !isRescanningFolder }
    var previewing = false             // Quick Look panel open (tracks `selected`)
    /// Changes when a scan or folder rescan starts, when a rescan swaps nodes
    /// and on leaving the scan.
    /// Views are rebuilt on it, so none keeps a node past a swap: an old
    /// node's `parent` is unowned.
    private(set) var treeID = 0

    var current: FileNode? { path.last ?? root }

    init() { loadRecents() }

    /// Show the folder picker, optionally pre-pointed near `start` so a quick
    /// location is one click away.
    func open(at start: URL? = nil) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Scan"
        panel.message = "Choose a folder to analyze"
        // Point at the parent so the target folder is selectable in one click.
        if let start { panel.directoryURL = start.deletingLastPathComponent() }
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.scan(url)
        }
    }

    /// Scan a quick location. If any prior grant covers it — the folder itself
    /// or an ancestor (e.g. Home granted once covers Desktop/Downloads) — scan
    /// instantly; otherwise open the picker to ask for access this once.
    func openQuick(_ url: URL) {
        if grantedBookmark(for: url) != nil {
            scan(url)
        } else {
            open(at: url)
        }
    }

    /// A stored bookmark that grants access to `target` — the folder itself or
    /// an ancestor we were previously given access to.
    private func grantedBookmark(for target: URL) -> Data? {
        let t = target.standardizedFileURL.path
        for r in recents {
            var stale = false
            guard let root = try? URL(resolvingBookmarkData: r.bookmark,
                                      options: .withSecurityScope,
                                      relativeTo: nil, bookmarkDataIsStale: &stale)
            else { continue }
            let rp = root.standardizedFileURL.path
            if rp == t || rp == "/" || t.hasPrefix(rp.hasSuffix("/") ? rp : rp + "/") {
                return r.bookmark
            }
        }
        return nil
    }

    /// Begin accessing whichever granted root covers `target`; returns that root
    /// (to stop later), or nil if no prior grant exists.
    func beginGrantedAccess(for target: URL) -> URL? {
        guard let data = grantedBookmark(for: target) else { return nil }
        var stale = false
        guard let root = try? URL(resolvingBookmarkData: data,
                                  options: .withSecurityScope,
                                  relativeTo: nil, bookmarkDataIsStale: &stale),
              root.startAccessingSecurityScopedResource() else { return nil }
        return root
    }

    /// Scan a folder dropped onto the welcome screen. Ignores files.
    func scan(dropped url: URL) {
        guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        else { return }
        scan(url)
    }

    func rescan() {
        guard let url = root?.url else { return }
        scan(url)
    }

    /// Rescan one directory atomically, keeping the old subtree visible until
    /// its replacement is complete.
    func rescan(_ node: FileNode) {
        guard node.isDirectory, !isScanning, !isReadingTree else { return }
        scanGeneration += 1
        let generation = scanGeneration
        largestTask?.cancel()
        treeID += 1
        isScanning = true
        scanningNode = node
        scannedCount = 0
        scannedBytes = 0
        selected = nil
        hovered = nil
        marked.removeAll()
        let progress = ScanProgress()
        let buffer = NodeBuffer()
        isRescanningFolder = true
        let tree = root
        // Derived from the parent chain: resolve while the ancestors are alive.
        let nodeURL = node.url
        let rootPath = root?.url.path ?? nodeURL.path
        isReadingTree = true
        let nodePath = nodeURL.path
        scanTask = Task.detached(priority: .userInitiated) {
            // Same accounting as the full scan: whatever the rest of the tree
            // already carries is not charged again inside `node`. Walking a
            // big tree takes about a second, hence off the main thread.
            let claimed = tree?.claims(excluding: node) ?? []
            await MainActor.run { self.isReadingTree = false }
            if Task.isCancelled { return }
            let registry = DirRegistry(rootPath: rootPath, claimed: claimed)
            // No live levels: only `node` is reported, and nothing is shown
            // until the swap.
            await Scanner.scanStreaming(nodeURL, parent: node, progress: progress,
                                        registry: registry, buffer: buffer, liveLevels: 0)
            if Task.isCancelled { return }
            await MainActor.run {
                guard self.scanGeneration == generation else { return }
                // Old nodes don't keep their parents alive: drop whatever
                // still points at them (marks can be made while scanning).
                self.marked.removeAll()
                self.selected = nil
                self.hovered = nil
                if node === self.root {
                    self.path = []
                } else if let i = self.path.firstIndex(where: { $0 === node }) {
                    self.path.removeSubrange((i + 1)...)
                }
                self.forgetOrders(within: node)
                self.mutateTree {
                    node.children = buffer.drain().events.reduce(into: []) { children, event in
                        if case .finished(_, let final) = event { children = final }
                    }
                    var current: FileNode? = node
                    while let item = current {
                        item.total()
                        current = item.parent
                    }
                    self.refreshAggregates()
                }
                let below = nodePath == "/" ? "/" : nodePath + "/"
                self.unreadable = self.unreadable
                    .filter { $0.key != nodePath && !$0.key.hasPrefix(below) }
                    .merging(registry.unreadable) { _, new in new }
                // A cancelled scan is now complete: what is still missing is "not in scan".
                if node === self.root, self.incomplete, let disk = self.disk {
                    let gap = disk.remainder(found: node.size) - self.trashed
                    self.notInScan = gap > 0 ? gap : nil
                }
                if node === self.root { self.incomplete = false }
                self.isRescanningFolder = false
                self.isScanning = false
                self.scanningNode = nil
                self.treeID += 1
                self.version += 1
            }
        }
        Task { @MainActor in
            while isScanning && scanGeneration == generation {
                scannedCount = progress.count
                scannedBytes = progress.bytes
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// Return to the welcome screen, discarding the current scan. Recents persist.
    func goHome() {
        scanGeneration += 1
        scanTask?.cancel()
        largestTask?.cancel()
        treeID += 1
        accessedURL?.stopAccessingSecurityScopedResource()
        accessedURL = nil
        root = nil
        path = []
        selected = nil
        hovered = nil
        marked.removeAll()
        isScanning = false
        scanningNode = nil
        isRescanningFolder = false
        notInScan = nil
        disk = nil
        unreadable = [:]
        unfinished = []
        orders = [:]
    }

    /// Root we hold a security-scoped access grant on (from the open panel), so
    /// reads and trashing work across the session. Released on next scan.
    private var accessedURL: URL?

    private var scanTask: Task<Void, Never>?
    /// Identifies the scan currently allowed to publish state. A cancelled task
    /// can finish after its replacement has started, so cancellation alone is
    /// not enough to keep its completion handler from ending the new scan.
    private var scanGeneration = 0

    /// Show the empty tree of a full scan of `url`; the scan's events fill it.
    /// Apart from `scan`, so that checks can feed a scan by hand.
    func begin(_ url: URL, disk: DiskSpace?) -> FileNode {
        isScanning = true
        scannedCount = 0
        scannedBytes = 0
        selected = nil
        hovered = nil
        marked.removeAll()
        // Publish an empty root now so results show as they stream in.
        let tree = FileNode(name: displayName(for: url),
                            isDirectory: true, parent: nil, fixedURL: url)
        root = tree
        scanningNode = tree
        unfinished = [tree.id]
        orders = [:]
        path = []
        version += 1
        unreadable = [:]
        notInScan = nil
        self.disk = disk
        incomplete = false
        trashed = 0
        isRescanningFolder = false
        return tree
    }

    /// The last events of a full scan are in: settle.
    func finish(_ buffer: NodeBuffer, unreadable: [String: Int32]) {
        guard let tree = root else { return }
        apply(buffer)
        self.unreadable = unreadable
        if let gap = disk?.remainder(found: tree.size), gap > 0 {
            notInScan = gap
        }
        isScanning = false
        scanningNode = nil
        version += 1
    }

    private func scan(_ url: URL) {
        scanGeneration += 1
        let generation = scanGeneration
        scanTask?.cancel()
        largestTask?.cancel()
        treeID += 1
        accessedURL?.stopAccessingSecurityScopedResource()
        // Prefer an existing grant (self or ancestor); else this is a fresh
        // user selection from the picker, which is itself granted.
        accessedURL = beginGrantedAccess(for: url)
            ?? (url.startAccessingSecurityScopedResource() ? url : nil)
        rememberRecent(url)        // bookmark while access is active
        let tree = begin(url, disk: DiskVolume.disk(at: url))
        let progress = ScanProgress()
        let buffer = NodeBuffer()
        let registry = DirRegistry(rootPath: url.path)
        scanTask = Task.detached(priority: .userInitiated) {
            await Scanner.scanStreaming(url, parent: tree, progress: progress,
                                        registry: registry, buffer: buffer)
            if Task.isCancelled { return }
            await MainActor.run {
                guard self.scanGeneration == generation else { return }
                self.finish(buffer, unreadable: registry.unreadable)
            }
        }
        // Poll the counter on the main actor at ~10fps, and drain the events
        // into the live tree at most 4 times a second.
        Task { @MainActor in
            var tick = 0
            while isScanning && scanGeneration == generation {
                scannedCount = progress.count
                scannedBytes = progress.bytes
                if tick % 3 == 0 { apply(buffer) }
                tick += 1
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// Apply a scan's news to the live tree: append or replace children and
    /// carry the size changes up to the root. No-op when nothing new arrived.
    /// Internal so that checks can step a scan.
    func apply(_ buffer: NodeBuffer) {
        let (events, credits) = buffer.drain()
        guard !events.isEmpty || !credits.isEmpty else { return }
        var touched: [ObjectIdentifier: FileNode] = [:]
        func grow(_ folder: FileNode, by bytes: Int64, shared: Bool) {
            var n: FileNode? = folder
            while let c = n {
                c.size += bytes
                if shared { c.isShared = true }
                touched[c.id] = c
                n = c.parent
            }
        }
        for event in events {
            switch event {
            case .found(let folder, let nodes):
                folder.children += nodes
                grow(folder, by: nodes.reduce(0) { $0 + $1.size },
                     shared: nodes.contains { $0.isShared })
                for node in nodes where node.isDirectory { unfinished.insert(node.id) }
            case .finished(let folder, let children):
                // Holds every node found before, so selection and marks stay.
                let size = children.reduce(Int64(0)) { $0 + $1.size }
                folder.children = children
                grow(folder, by: size - folder.size, shared: children.contains { $0.isShared })
                unfinished.remove(folder.id)
            }
        }
        for (folder, bytes) in credits.values { grow(folder, by: bytes, shared: false) }
        for node in touched.values { node.invalidate() }
        refreshAggregates()
        version += 1
        // An open "Other" is filled by its parent's order.
        if isLive {
            for other in path where other.isAggregate { _ = order(of: other.parent!) }
        }
    }

    /// Cancel an in-flight scan, keeping whatever was on screen before it.
    func cancelScan() {
        if isLive { incomplete = true }
        scanGeneration += 1
        scanTask?.cancel()
        isScanning = false
        scanningNode = nil
        isRescanningFolder = false
        version += 1
        // Re-grant access to the still-displayed root (the cancelled scan may
        // have swapped the security scope to a different folder).
        accessedURL?.stopAccessingSecurityScopedResource()
        if let u = root?.url, u.startAccessingSecurityScopedResource() {
            accessedURL = u
        } else {
            accessedURL = nil
        }
    }

    // MARK: Recent folders (security-scoped bookmarks)

    private static let recentsKey = "recentBookmarks"

    var recents: [RecentFolder] = []

    private func loadRecents() {
        let datas = UserDefaults.standard.array(forKey: Self.recentsKey) as? [Data] ?? []
        // Dedup on load — keep the newest (first) entry per folder. Stale
        // dupes can lurk in UserDefaults from earlier URL-comparison misses.
        var seen = Set<String>()
        recents = datas.compactMap { data in
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: data,
                                     options: .withSecurityScope,
                                     relativeTo: nil, bookmarkDataIsStale: &stale)
            else { return nil }
            let key = url.standardizedFileURL.path
            guard !seen.contains(key) else { return nil }
            seen.insert(key)
            return RecentFolder(url: url, bookmark: data)
        }
        if recents.map(\.bookmark) != datas { saveRecents() }
    }

    private func saveRecents() {
        UserDefaults.standard.set(recents.map(\.bookmark), forKey: Self.recentsKey)
    }

    /// Bookmark a freshly scanned folder so it re-opens instantly later.
    func rememberRecent(_ url: URL) {
        guard let data = try? url.bookmarkData(options: .withSecurityScope,
                                               includingResourceValuesForKeys: nil,
                                               relativeTo: nil) else { return }
        // Compare by path string, not URL equality — bookmark-resolved and
        // panel-picked URLs for the same folder can differ in internal form.
        let key = url.standardizedFileURL.path
        recents.removeAll { $0.url.standardizedFileURL.path == key }
        recents.insert(RecentFolder(url: url, bookmark: data), at: 0)
        if recents.count > 8 { recents.removeLast(recents.count - 8) }
        saveRecents()
    }

    /// Drop recents living on `volume`, so ejecting a disk clears its folders
    /// from the welcome screen. Their bookmarks are dead until it remounts.
    func forgetRecents(under volume: URL) {
        let root = volume.standardizedFileURL.path
        guard root != "/" else { return }        // boot volume can't be ejected
        let before = recents.count
        recents.removeAll {
            let p = $0.url.standardizedFileURL.path
            return p == root || p.hasPrefix(root + "/")
        }
        if recents.count != before { saveRecents() }
    }

    func scanRecent(_ r: RecentFolder) {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: r.bookmark,
                                 options: .withSecurityScope,
                                 relativeTo: nil, bookmarkDataIsStale: &stale) else {
            recents.removeAll { $0.id == r.id }       // bookmark went dead
            saveRecents()
            return
        }
        scan(url)
    }

    /// Open `node`, which may be several folders below the current one.
    func drill(into node: FileNode) {
        guard node.isDirectory, !node.children.isEmpty, node !== current else { return }
        // An "Other" folder's items hang off the real folder above it.
        let base = current.flatMap { $0.isAggregate ? $0.parent : $0 }
        var chain: [FileNode] = []
        var n: FileNode? = node
        while let c = n, c !== base { chain.append(c); n = c.parent }
        if n == nil { path = []; chain.removeLast() }   // not below: from the root
        path += chain.reversed()
        selected = nil
        hovered = nil
    }

    /// Up one folder, never past the scan root. Selects the folder just left.
    func goUp() {
        guard let left = path.popLast() else { return }
        selected = left
        hovered = nil
    }

    /// Make `node`'s real parent the current folder and select it.
    func showInEnclosingFolder(_ node: FileNode) {
        var chain: [FileNode] = []
        var n = node.parent
        while let c = n, c.parent != nil { chain.append(c); n = c.parent }
        path = chain.reversed()
        selected = node
        hovered = nil
    }

    // MARK: Reserved space

    /// What the chart of `folder` shows besides its items: only at the root of
    /// a whole disk, and it stays after the scan so that nothing jumps.
    func reserved(for folder: FileNode) -> [ReservedSpace] {
        guard let disk, folder === root else { return [] }
        let missing = isLive || incomplete
        // A finished scan shows the same figure as the path bar.
        let rest = missing ? disk.remainder(found: folder.size) - trashed : notInScan ?? 0
        return disk.reserved(
            rest: rest, name: isLive ? "Not scanned yet" : incomplete ? "Not scanned" : "Not in scan",
            trashed: trashed)
    }

    /// The circle or area of `folder`'s chart: its items fill 0..<`found`, the
    /// reserved parts follow.
    func parts(of folder: FileNode) -> DiskSpace.Parts {
        disk?.parts(scanned: folder.size, reserved: reserved(for: folder)) ?? (found: 1, reserved: [])
    }

    // MARK: Calm charts

    /// A full scan is filling the tree on screen. A folder rescan is not live:
    /// its old contents stay until the swap.
    var isLive: Bool { isScanning && !isRescanningFolder }

    /// While live, a folder's items keep the place they got when they first
    /// became big enough to draw; the smaller ones are lumped into one "Other".
    /// The order stays after the scan, so that nothing jumps when it ends.
    private struct Order {
        let folder: FileNode
        var placed: [FileNode] = []
        var ids: Set<ObjectIdentifier> = []
        var other: FileNode?
        var hues: [ObjectIdentifier: Int] = [:]
        var places = 0          // ever given: hues don't move up when one leaves
        var shown: [FileNode] = []
        var version = -1
    }

    /// Created only while live. They hold nodes strongly and `parent` is
    /// unowned: see `forgetOrders`.
    @ObservationIgnored private var orders: [ObjectIdentifier: Order] = [:]

    /// Call while everything is still alive, before `node`'s subtree is replaced
    /// or removed: the orders in it would outlive their folders' ancestors, and a
    /// new node could reuse the key.
    private func forgetOrders(within node: FileNode) {
        orders = orders.filter { !$0.value.folder.isWithin([node.id]) }
    }

    /// `folder` shows its items in the order of the scan, not by size.
    func isOrdered(_ folder: FileNode) -> Bool { isLive || orders[folder.id] != nil }

    private func order(of folder: FileNode) -> Order {
        var order = orders[folder.id] ?? Order(folder: folder)
        guard order.version != version else { return order }
        // Trashed, or moved out of an "Other".
        let present = Set(folder.children.map(\.id))
        for node in order.placed where !present.contains(node.id) {
            order.ids.remove(node.id)
            order.hues[node.id] = nil
        }
        order.placed.removeAll { !present.contains($0.id) }
        // About half a degree of the folder's circle; on a disk, of the disk.
        let whole = (folder === root ? disk?.capacity : nil) ?? folder.size
        var rest: [FileNode] = []
        for child in folder.sortedChildren where !order.ids.contains(child.id) {
            if folder.isAggregate || child.size >= whole / 720 {
                order.placed.append(child)
                order.ids.insert(child.id)
                order.hues[child.id] = order.places % Self.hueSlots
                order.places += 1
            } else {
                rest.append(child)
            }
        }
        if let other = order.other {
            other.children = rest
            other.aggregatedCount = rest.count
            other.total()
        } else if rest.count > 1 {
            order.other = FileNode.aggregate(of: rest, parent: folder)
        }
        order.shown = order.placed + (rest.count > 1 ? [order.other!] : rest)
        order.version = version
        orders[folder.id] = order
        return order
    }

    /// The items of `folder` as a chart draws them.
    func shown(_ folder: FileNode) -> [FileNode] {
        isOrdered(folder) ? order(of: folder).shown : folder.displayChildren
    }

    /// The items of `folder` as a list shows them. `kept: false` for a list that
    /// came after the scan: by size, with every item.
    func listed(_ folder: FileNode, kept: Bool = true) -> [FileNode] {
        guard isLive || kept && isOrdered(folder) else { return folder.listedChildren }
        let order = order(of: folder)
        return order.shown + folder.children
            .filter { $0.size == 0 && $0.isShared && !order.ids.contains($0.id) }
            .sorted { $0.name < $1.name }
    }

    nonisolated static let hueSlots = 6

    /// Node → hue index for the items of `folder`, by their place. "Other", and
    /// what is lumped into it, has none.
    func hues(_ folder: FileNode) -> [ObjectIdentifier: Int] {
        guard !isOrdered(folder) else { return order(of: folder).hues }
        return Dictionary(uniqueKeysWithValues: folder.displayChildren.enumerated()
            .compactMap { $1.isAggregate ? nil : ($1.id, $0 % Self.hueSlots) })
    }

    // MARK: Largest files

    /// Held while the tree is read off the main thread, and to mutate it.
    /// Internal so that checks can keep the reader out.
    let treeLock = NSLock()
    /// For checks: called by the reader once it is done with the tree.
    @ObservationIgnored var largestReadDone: (@Sendable () -> Void)?
    private var largestTask: Task<[FileNode], Never>?

    /// Every change to an already scanned tree goes through here: it stops the
    /// reader and waits for it to let go (it checks once per folder).
    private func mutateTree(_ change: () -> Void) {
        largestTask?.cancel()
        treeLock.withLock(change)
    }

    /// Nil while scanning, or if a newer request or a tree change overtook it.
    /// `ancestors` must live as long as `files`: `parent` is unowned, so a row
    /// has to keep what it hangs off alive after the tree has dropped it.
    func largestFiles(below folder: FileNode) async
        -> (files: [FileNode], ancestors: [FileNode])? {
        guard !isScanning else { return nil }
        let version = version, root = root
        largestTask?.cancel()
        let lock = treeLock, done = largestReadDone
        let task = Task.detached(priority: .userInitiated) {
            defer { done?() }
            // Cancellation is checked under the lock, so a reader that lost the
            // race to a mutation reads nothing.
            return lock.withLock { folder.largestFiles(limit: 100) }
        }
        largestTask = task
        let files = await task.value
        // The reader may have finished before the tree went away: don't touch a
        // parent unless this is still the tree it read.
        guard !task.isCancelled, version == self.version, root === self.root else { return nil }
        var ancestors: [FileNode] = []
        for file in files {
            var n = file.parent
            while let c = n { ancestors.append(c); n = c.parent }
        }
        return (files, ancestors)
    }

    /// Pop the navigation stack back to `node` (a breadcrumb), or to root if nil.
    func navigate(to node: FileNode?) {
        hovered = nil
        guard let node else { path = []; selected = nil; return }
        if let i = path.firstIndex(where: { $0 === node }) {
            path.removeSubrange((i + 1)...)
        }
        selected = nil
    }

    var breadcrumbs: [FileNode] {
        guard let root else { return [] }
        return [root] + path
    }

    func reveal(_ node: FileNode) {
        guard !node.isAggregate else { return }
        NSWorkspace.shared.activateFileViewerSelecting([node.url])
    }

    // MARK: Quick Look preview

    /// Toggle the preview panel on the current selection. Space when open closes
    /// it; space when closed opens it for the selected node (if previewable).
    func togglePreview() {
        if previewing { previewing = false }
        else if let s = selected, !s.isAggregate { previewing = true }
    }

    func closePreview() { previewing = false }

    /// Open the preview for a specific node (from the context menu). Selects the
    /// node first so arrow-key navigation continues from it while the panel is open.
    func startPreview(_ node: FileNode) {
        guard !node.isAggregate else { return }
        selected = node
        previewing = true
    }

    // MARK: Mark-for-deletion flow

    /// Items staged for trashing, keyed by node identity (marks reference
    /// live nodes of the current tree, so identity is the natural key).
    var marked: [ObjectIdentifier: FileNode] = [:]
    var lastError: String?

    func isMarked(_ node: FileNode) -> Bool { marked[node.id] != nil }

    func toggleMark(_ node: FileNode) {
        guard node.parent != nil, !node.isAggregate else { return }
        if marked[node.id] != nil { marked[node.id] = nil }
        else { marked[node.id] = node }
    }

    func clearMarks() { marked.removeAll() }

    /// Marked, or inside a marked folder.
    func isDoomed(_ node: FileNode) -> Bool { node.isWithin(Set(marked.keys)) }

    /// An item inside a marked folder is already counted with that folder.
    var markedTotal: Int64 {
        let ids = Set(marked.keys)
        return marked.values.reduce(0) {
            $0 + ($1.parent?.isWithin(ids) == true ? 0 : $1.size)
        }
    }

    /// Move every marked item to the Trash. Deepest paths first so trashing a
    /// folder never invalidates a child we haven't processed yet.
    func cleanMarked() {
        guard canTrash else { return }
        let nodes = marked.values.sorted {
            $0.url.pathComponents.count > $1.url.pathComponents.count
        }
        var failures: [String] = []
        var freed: Int64 = 0
        for node in nodes {
            do {
                let size = node.size
                try FileManager.default.trashItem(at: node.url, resultingItemURL: nil)
                remove(node)
                freed += size
            } catch {
                failures.append("\(node.name): \(error.localizedDescription)")
            }
        }
        ReclaimedLog.shared.record(freed, origin: .scan,
                                   source: root?.name ?? "Scanned folder")
        trashed += freed
        marked.removeAll()
        lastError = failures.isEmpty ? nil
            : "Couldn't trash \(failures.count) item(s):\n" + failures.joined(separator: "\n")
        version += 1
    }

    /// Detach a node from the tree and subtract its size up the chain.
    private func remove(_ node: FileNode) {
        guard let parent = node.parent,
              let idx = parent.children.firstIndex(where: { $0 === node }) else { return }
        // Leave the folders that go with it.
        if let i = path.firstIndex(where: { $0.isWithin([node.id]) }) {
            path.removeSubrange(i...)
        }
        if selected?.isWithin([node.id]) == true { selected = nil }
        if hovered?.isWithin([node.id]) == true { hovered = nil }
        forgetOrders(within: node)
        mutateTree {
            parent.children.remove(at: idx)
            var p: FileNode? = parent
            while let n = p {
                n.size -= node.size
                n.isShared = n.children.contains { $0.isShared }
                n.invalidate()
                p = n.parent
            }
            refreshAggregates()
        }
    }

    /// Open "Other" folders hold their own list of children: keep it current.
    private func refreshAggregates() {
        for other in path where other.isAggregate {
            let present = Set(other.parent?.children.map(\.id) ?? [])
            other.children.removeAll { !present.contains($0.id) }
            other.aggregatedCount = other.children.count
            other.total()
        }
    }
}

extension Int64 {
    var byteString: String { formatted(.byteCount(style: .file)) }

    /// Fixed one-decimal byte string (e.g. "12.30 MB") — width-stable for
    /// live counters where unit transitions and integer/decimal flips would
    /// otherwise make the pill jump.
    var byteStringFixed: String {
        Self.fixedFormatter.string(fromByteCount: self)
    }

    private static let fixedFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useKB, .useMB, .useGB, .useTB, .usePB]
        f.zeroPadsFractionDigits = true
        return f
    }()
}

/// A previously scanned folder, re-openable via its security-scoped bookmark.
struct RecentFolder: Identifiable {
    let url: URL
    let bookmark: Data
    var id: URL { url }
}

/// What is known about a whole disk before it is scanned. The parts a chart
/// reserves: found + remainder + free == capacity, none of them negative.
nonisolated struct DiskSpace: Equatable {
    let capacity: Int64
    let used: Int64

    init(capacity: Int64, used: Int64) {
        self.capacity = max(0, capacity)
        self.used = min(max(0, used), self.capacity)
    }

    var free: Int64 { capacity - used }
    /// A scan can count more than is used (shared data): never past `used`.
    func found(_ scanned: Int64) -> Int64 { min(max(0, scanned), used) }
    /// Used space the scan has not (yet) found.
    func remainder(found scanned: Int64) -> Int64 { used - found(scanned) }
}

/// Space of a scanned disk that no folder stands for. Not a node: it can't be
/// selected, marked or opened.
struct ReservedSpace: Identifiable {
    enum Kind { case unscanned, trashed, free }
    let kind: Kind
    let name: String
    let size: Int64
    var id: Kind { kind }
}

extension DiskSpace {
    typealias Parts = (found: Double, reserved: [(space: ReservedSpace, from: Double, to: Double)])

    /// What a chart reserves, with `rest` of the used space not found.
    func reserved(rest: Int64, name: String, trashed: Int64 = 0) -> [ReservedSpace] {
        [
            ReservedSpace(kind: .unscanned, name: name, size: rest),
            ReservedSpace(kind: .trashed, name: "Moved to Trash", size: trashed),
            ReservedSpace(kind: .free, name: "Free space", size: free),
        ].filter { $0.size > 0 }
    }

    /// Shares of the circle after `scanned` bytes of items.
    func parts(scanned: Int64, reserved: [ReservedSpace]) -> Parts {
        guard !reserved.isEmpty else { return (1, []) }
        // Items are scaled to fit if the scan counts more than the disk uses.
        let found = Double(found(scanned))
        let whole = found + reserved.reduce(0) { $0 + Double($1.size) }
        var at = found
        return (found / whole, reserved.map { space in
            defer { at += Double(space.size) }
            return (space, at / whole, (at + Double(space.size)) / whole)
        })
    }

    /// Home's ring: a scan of this disk before anything is found.
    var unscanned: Parts {
        parts(scanned: 0, reserved: reserved(rest: used, name: "Not scanned yet"))
    }
}

/// A mounted volume, with capacity read straight from the filesystem (no scan
/// or access grant needed).
struct DiskVolume: Identifiable {
    let url: URL
    let name: String
    let total: Int64
    let used: Int64
    var id: URL { url }

    var fraction: Double { total > 0 ? Double(used) / Double(total) : 0 }

    static var all: [DiskVolume] {
        let keys: Set<URLResourceKey> = [
            .volumeNameKey,
            .volumeIsBrowsableKey, .volumeIsLocalKey,
        ]
        let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: Array(keys),
            options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { url in
            guard let v = try? url.resourceValues(forKeys: keys),
                  v.volumeIsBrowsable == true, v.volumeIsLocal == true,
                  let (total, used) = space(at: url) else { return nil }
            return DiskVolume(url: url, name: v.volumeName ?? url.lastPathComponent,
                              total: total, used: used)
        }
    }

    /// The known space of `url` if it is a whole disk ("/" or a volume under /Volumes).
    static func disk(at url: URL) -> DiskSpace? {
        let isVolume = (try? url.resourceValues(forKeys: [.isVolumeKey]))?.isVolume == true
        guard url.path == "/" || (url.path.hasPrefix("/Volumes/") && isVolume) else { return nil }
        return space(at: url).map { DiskSpace(capacity: $0.total, used: $0.used) }
    }

    /// Capacity and bytes physically in use (for APFS: the whole container).
    /// Purgeable data counts as used, so it matches what a scan can find.
    private static func space(at url: URL) -> (total: Int64, used: Int64)? {
        let v = try? URL(fileURLWithPath: url.path)    // fresh URL: values are cached
            .resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey])
        guard let total = v?.volumeTotalCapacity, total > 0,
              let free = v?.volumeAvailableCapacity else { return nil }
        return (Int64(total), Int64(total - free))
    }
}

/// Common starting points shown on the welcome screen.
struct QuickLocation: Identifiable {
    let name: String
    let icon: String
    let url: URL
    var id: String { name }

    /// The user's *real* home. In a sandbox, FileManager reports the container
    /// path instead, so read it from the password database.
    static var realHome: URL {
        if let pw = getpwuid(getuid()) {
            return URL(fileURLWithPath: String(cString: pw.pointee.pw_dir))
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    static var all: [QuickLocation] {
        let home = realHome
        return [
            .init(name: "Home", icon: "house", url: home),
            .init(name: "Desktop", icon: "menubar.dock.rectangle", url: home.appending(path: "Desktop")),
            .init(name: "Downloads", icon: "arrow.down.circle", url: home.appending(path: "Downloads")),
            .init(name: "Applications", icon: "square.grid.2x2", url: URL(filePath: "/Applications")),
        ]
    }
}
